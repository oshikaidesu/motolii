// In-memory MPEG-4 part 2 datamosh via linked FFmpeg C API (no shell/CLI).
#include "media/video_datamosh.h"

#include "base/cache_folder.h"
#include "base/hash.h"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/imgutils.h>
#include <libavutil/mathematics.h>
#include <libavutil/opt.h>
#include <libswscale/swscale.h>
}

#ifdef _WIN32
#include <filesystem>
#else
#include <sys/stat.h>
#endif

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <map>
#include <mutex>
#include <string>
#include <system_error>
#include <thread>

namespace motolii {

std::atomic<bool> mosh_done{false};

namespace {

struct InputVideo {
  AVFormatContext* fmt = nullptr;
  AVCodecContext* dec = nullptr;
  int stream = -1;
  AVRational tb{1, 30};
  AVRational fps{30, 1};
  int w = 0, h = 0;

  ~InputVideo() {
    if (dec) avcodec_free_context(&dec);
    if (fmt) avformat_close_input(&fmt);
  }

  bool open(const std::string& path) {
    if (avformat_open_input(&fmt, path.c_str(), nullptr, nullptr) < 0)
      return false;
    if (avformat_find_stream_info(fmt, nullptr) < 0) return false;
    stream = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (stream < 0) return false;
    AVStream* st = fmt->streams[stream];
    const AVCodec* codec = avcodec_find_decoder(st->codecpar->codec_id);
    if (!codec) return false;
    dec = avcodec_alloc_context3(codec);
    if (!dec) return false;
    if (avcodec_parameters_to_context(dec, st->codecpar) < 0) return false;
    if (avcodec_open2(dec, codec, nullptr) < 0) return false;
    tb = st->time_base;
    AVRational guessed = av_guess_frame_rate(fmt, st, nullptr);
    if (guessed.num > 0 && guessed.den > 0) fps = guessed;
    w = dec->width;
    h = dec->height;
    return w > 0 && h > 0;
  }
};

struct Mp4Writer {
  AVFormatContext* fmt = nullptr;
  AVCodecContext* enc = nullptr;
  AVStream* st = nullptr;
  int64_t nextPts = 0;
  bool headerWritten = false;

  ~Mp4Writer() { close(false); }

  bool open(const std::string& path, int w, int h, AVRational fps) {
    if (avformat_alloc_output_context2(&fmt, nullptr, "mp4", path.c_str()) < 0 ||
        !fmt)
      return false;
    const AVCodec* codec = nullptr;
    for (const char* name :
         {"h264_videotoolbox", "h264_nvenc", "h264_qsv", "h264_amf", "h264_mf",
          "h264_vaapi", "libopenh264", "libx264"}) {
      if ((codec = avcodec_find_encoder_by_name(name))) break;
    }
    if (!codec) codec = avcodec_find_encoder(AV_CODEC_ID_H264);
    if (!codec) codec = avcodec_find_encoder(AV_CODEC_ID_MPEG4);
    if (!codec) return false;

    st = avformat_new_stream(fmt, codec);
    if (!st) return false;
    enc = avcodec_alloc_context3(codec);
    if (!enc) return false;
    enc->width = w;
    enc->height = h;
    enc->pix_fmt = AV_PIX_FMT_YUV420P;
    enc->time_base = av_inv_q(fps);
    enc->framerate = fps;
    enc->gop_size = std::max(1, (int)std::lround(av_q2d(fps)));
    enc->max_b_frames = 0;
    if (std::strcmp(codec->name, "h264_videotoolbox") == 0) {
      enc->flags |= AV_CODEC_FLAG_QSCALE;
      enc->global_quality = 68 * FF_QP2LAMBDA;
      av_opt_set(enc->priv_data, "realtime", "0", 0);
    } else if (std::strcmp(codec->name, "libx264") == 0) {
      av_opt_set(enc->priv_data, "crf", "17", 0);
    } else {
      enc->bit_rate = 8000000;
    }
    if (fmt->oformat->flags & AVFMT_GLOBALHEADER)
      enc->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
    if (avcodec_open2(enc, codec, nullptr) < 0) {
      // Fallback to software MPEG-4 if hardware H.264 refuses parameters.
      avcodec_free_context(&enc);
      codec = avcodec_find_encoder(AV_CODEC_ID_MPEG4);
      if (!codec) return false;
      enc = avcodec_alloc_context3(codec);
      if (!enc) return false;
      enc->width = w;
      enc->height = h;
      enc->pix_fmt = AV_PIX_FMT_YUV420P;
      enc->time_base = av_inv_q(fps);
      enc->framerate = fps;
      enc->flags |= AV_CODEC_FLAG_QSCALE;
      enc->global_quality = 3 * FF_QP2LAMBDA;
      if (fmt->oformat->flags & AVFMT_GLOBALHEADER)
        enc->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
      if (avcodec_open2(enc, codec, nullptr) < 0) return false;
    }
    if (avcodec_parameters_from_context(st->codecpar, enc) < 0) return false;
    st->time_base = enc->time_base;
    if (!(fmt->oformat->flags & AVFMT_NOFILE)) {
      if (avio_open(&fmt->pb, path.c_str(), AVIO_FLAG_WRITE) < 0) return false;
    }
    AVDictionary* opts = nullptr;
    av_dict_set(&opts, "movflags", "+faststart", 0);
    const int ret = avformat_write_header(fmt, &opts);
    av_dict_free(&opts);
    if (ret < 0) return false;
    headerWritten = true;
    return true;
  }

  bool write_frame(AVFrame* frame, AVPacket* outPkt) {
    if (frame) {
      frame->pts = nextPts++;
      frame->pict_type = AV_PICTURE_TYPE_NONE;
    }
    if (avcodec_send_frame(enc, frame) < 0) return false;
    while (true) {
      const int r = avcodec_receive_packet(enc, outPkt);
      if (r == AVERROR(EAGAIN) || r == AVERROR_EOF) return true;
      if (r < 0) return false;
      av_packet_rescale_ts(outPkt, enc->time_base, st->time_base);
      outPkt->stream_index = st->index;
      const int wret = av_interleaved_write_frame(fmt, outPkt);
      av_packet_unref(outPkt);
      if (wret < 0) return false;
    }
  }

  bool close(bool finalize) {
    bool ok = true;
    if (finalize && enc && headerWritten) {
      AVPacket* pkt = av_packet_alloc();
      if (pkt) {
        ok = write_frame(nullptr, pkt);
        av_packet_free(&pkt);
      }
      if (av_write_trailer(fmt) < 0) ok = false;
      headerWritten = false;
    }
    if (enc) avcodec_free_context(&enc);
    if (fmt) {
      if (!(fmt->oformat->flags & AVFMT_NOFILE) && fmt->pb)
        avio_closep(&fmt->pb);
      avformat_free_context(fmt);
      fmt = nullptr;
    }
    st = nullptr;
    return ok;
  }
};

AVCodecContext* open_mpeg4_encoder(int w, int h, AVRational fps) {
  const AVCodec* codec = avcodec_find_encoder(AV_CODEC_ID_MPEG4);
  if (!codec) return nullptr;
  AVCodecContext* enc = avcodec_alloc_context3(codec);
  if (!enc) return nullptr;
  enc->width = w;
  enc->height = h;
  enc->pix_fmt = AV_PIX_FMT_YUV420P;
  enc->time_base = av_inv_q(fps);
  enc->framerate = fps;
  enc->gop_size = 100000;
  enc->max_b_frames = 0;
  enc->flags |= AV_CODEC_FLAG_QSCALE;
  enc->global_quality = 3 * FF_QP2LAMBDA;
  if (avcodec_open2(enc, codec, nullptr) < 0) {
    avcodec_free_context(&enc);
    return nullptr;
  }
  return enc;
}

// Scales `src` into `dst` (pre-allocated W×H YUV420P) preserving aspect ratio
// with centered black letterbox/pillarbox padding.
bool scale_and_pad(SwsContext*& sws, int& swsW, int& swsH, int& swsFmt,
                   int& fitW, int& fitH, const AVFrame* src, AVFrame* dst,
                   AVFrame* scaled) {
  const int W = dst->width, H = dst->height;
  const double sx = (double)W / std::max(1, src->width);
  const double sy = (double)H / std::max(1, src->height);
  const double s = std::min(sx, sy);
  const int fw = std::max(2, std::min(W, ((int)std::lround(src->width * s)) & ~1));
  const int fh = std::max(2, std::min(H, ((int)std::lround(src->height * s)) & ~1));

  if (!sws || swsW != src->width || swsH != src->height ||
      swsFmt != src->format || fitW != fw || fitH != fh) {
    if (sws) sws_freeContext(sws);
    sws = sws_getContext(src->width, src->height, (AVPixelFormat)src->format,
                         fw, fh, AV_PIX_FMT_YUV420P, SWS_BILINEAR, nullptr,
                         nullptr, nullptr);
    if (!sws) return false;
    swsW = src->width;
    swsH = src->height;
    swsFmt = src->format;
    fitW = fw;
    fitH = fh;
    av_frame_unref(scaled);
    scaled->format = AV_PIX_FMT_YUV420P;
    scaled->width = fw;
    scaled->height = fh;
    if (av_frame_get_buffer(scaled, 32) < 0) return false;
  }

  if (av_frame_make_writable(dst) < 0) return false;
  // Direct scale when dimensions already match exactly.
  if (fw == W && fh == H) {
    sws_scale(sws, src->data, src->linesize, 0, src->height, dst->data,
              dst->linesize);
    return true;
  }

  if (av_frame_make_writable(scaled) < 0) return false;
  sws_scale(sws, src->data, src->linesize, 0, src->height, scaled->data,
            scaled->linesize);

  // Fill black (Y=16, U=128, V=128) then center-blit the scaled YUV420P planes.
  for (int y = 0; y < H; ++y)
    std::memset(dst->data[0] + y * dst->linesize[0], 16, (size_t)W);
  for (int y = 0; y < H / 2; ++y) {
    std::memset(dst->data[1] + y * dst->linesize[1], 128, (size_t)(W / 2));
    std::memset(dst->data[2] + y * dst->linesize[2], 128, (size_t)(W / 2));
  }
  const int ox = ((W - fw) / 2) & ~1;
  const int oy = ((H - fh) / 2) & ~1;
  for (int y = 0; y < fh; ++y) {
    std::memcpy(dst->data[0] + (oy + y) * dst->linesize[0] + ox,
                scaled->data[0] + y * scaled->linesize[0], (size_t)fw);
  }
  for (int y = 0; y < fh / 2; ++y) {
    std::memcpy(dst->data[1] + (oy / 2 + y) * dst->linesize[1] + ox / 2,
                scaled->data[1] + y * scaled->linesize[1], (size_t)(fw / 2));
    std::memcpy(dst->data[2] + (oy / 2 + y) * dst->linesize[2] + ox / 2,
                scaled->data[2] + y * scaled->linesize[2], (size_t)(fw / 2));
  }
  return true;
}

// Pumps all encoded packets from `m4enc` into `m4dec` (dropping keyframes when
// `dropKeyframes` is true) and writes decoded frames to `writer`.
bool pump_mosh_packets(AVCodecContext* m4enc, AVCodecContext* m4dec,
                       Mp4Writer& writer, AVPacket* m4pkt, AVFrame* decFrame,
                       AVPacket* outPkt, bool dropKeyframes,
                       int& writtenFrames) {
  while (true) {
    const int er = avcodec_receive_packet(m4enc, m4pkt);
    if (er == AVERROR(EAGAIN) || er == AVERROR_EOF) return true;
    if (er < 0) return false;
    const bool isKey = (m4pkt->flags & AV_PKT_FLAG_KEY) != 0;
    if (dropKeyframes && isKey) {
      av_packet_unref(m4pkt);
      continue;
    }
    const int sr = avcodec_send_packet(m4dec, m4pkt);
    av_packet_unref(m4pkt);
    if (sr < 0 && sr != AVERROR_INVALIDDATA) return false;
    while (true) {
      const int dr = avcodec_receive_frame(m4dec, decFrame);
      if (dr == AVERROR(EAGAIN) || dr == AVERROR_EOF) break;
      if (dr < 0) break;
      if (!writer.write_frame(decFrame, outPkt)) return false;
      ++writtenFrames;
      av_frame_unref(decFrame);
    }
  }
}

// Feeds frames from `in` (up to `maxSec`, or all when `maxSec < 0`) resampled
// to `fps` through `m4enc` -> `m4dec` -> `writer`.
bool stream_clip_through_mosh(InputVideo& in, double maxSec, AVRational fps,
                              AVCodecContext* m4enc, AVCodecContext* m4dec,
                              Mp4Writer& writer, AVFrame* yuv, AVFrame* scaled,
                              AVFrame* decFrame, AVPacket* m4pkt,
                              AVPacket* outPkt, bool dropKeyframes,
                              int& writtenFrames) {
  AVPacket* inPkt = av_packet_alloc();
  AVFrame* raw = av_frame_alloc();
  SwsContext* sws = nullptr;
  int swsW = 0, swsH = 0, swsFmt = -1, fitW = 0, fitH = 0;
  const double step = 1.0 / av_q2d(fps);
  int64_t encPts = 0;
  double nextOutSec = 0.0;
  bool haveBase = false;
  double baseSec = 0.0;
  bool hasBuffered = false;
  bool ok = true;

  auto emit_at_fps = [&](double tSec) -> bool {
    if (maxSec >= 0.0 && tSec >= maxSec) return true;
    while (nextOutSec <= tSec + 1e-6 &&
           (maxSec < 0.0 || nextOutSec < maxSec - 1e-6)) {
      yuv->pts = encPts++;
      yuv->pict_type = AV_PICTURE_TYPE_NONE;
      if (avcodec_send_frame(m4enc, yuv) < 0) return false;
      if (!pump_mosh_packets(m4enc, m4dec, writer, m4pkt, decFrame, outPkt,
                             dropKeyframes, writtenFrames))
        return false;
      nextOutSec += step;
    }
    return true;
  };

  auto handle_decoded = [&]() -> bool {
    while (true) {
      const int r = avcodec_receive_frame(in.dec, raw);
      if (r == AVERROR(EAGAIN) || r == AVERROR_EOF) return true;
      if (r < 0) return false;
      const int64_t ts = raw->best_effort_timestamp;
      double tSec = ts == AV_NOPTS_VALUE ? nextOutSec : ts * av_q2d(in.tb);
      if (!haveBase) {
        haveBase = true;
        baseSec = tSec;
      }
      tSec = std::max(0.0, tSec - baseSec);
      if (maxSec >= 0.0 && tSec >= maxSec) {
        av_frame_unref(raw);
        return true;
      }
      if (!scale_and_pad(sws, swsW, swsH, swsFmt, fitW, fitH, raw, yuv,
                         scaled)) {
        av_frame_unref(raw);
        return false;
      }
      hasBuffered = true;
      av_frame_unref(raw);
      if (!emit_at_fps(tSec)) return false;
    }
  };

  while (ok && av_read_frame(in.fmt, inPkt) >= 0) {
    if (inPkt->stream_index == in.stream) {
      if (avcodec_send_packet(in.dec, inPkt) >= 0) ok = handle_decoded();
    }
    av_packet_unref(inPkt);
    if (maxSec >= 0.0 && nextOutSec >= maxSec - 1e-6) break;
  }
  if (ok) {
    avcodec_send_packet(in.dec, nullptr);
    ok = handle_decoded();
  }
  // Ensure at least one frame from clip A is emitted even if `at` is tiny.
  if (ok && hasBuffered && encPts == 0) {
    yuv->pts = encPts++;
    yuv->pict_type = AV_PICTURE_TYPE_NONE;
    ok = avcodec_send_frame(m4enc, yuv) >= 0 &&
         pump_mosh_packets(m4enc, m4dec, writer, m4pkt, decFrame, outPkt,
                           dropKeyframes, writtenFrames);
  }
  if (ok) {
    avcodec_send_frame(m4enc, nullptr);
    ok = pump_mosh_packets(m4enc, m4dec, writer, m4pkt, decFrame, outPkt,
                           dropKeyframes, writtenFrames);
  }
  if (sws) sws_freeContext(sws);
  av_frame_free(&raw);
  av_packet_free(&inPkt);
  return ok;
}

}  // namespace

bool mosh_build(const std::string& film, double at, const std::string& with,
                const std::string& out) {
  InputVideo inA, inB;
  if (!inA.open(film) || !inB.open(with)) return false;

  const int W = std::max(2, inA.w & ~1);
  const int H = std::max(2, inA.h & ~1);
  const AVRational fps = inA.fps;
  const std::string tmp = out + ".tmp.mp4";

  Mp4Writer writer;
  if (!writer.open(tmp, W, H, fps)) return false;

  const AVCodec* m4decCodec = avcodec_find_decoder(AV_CODEC_ID_MPEG4);
  if (!m4decCodec) return false;
  AVCodecContext* m4dec = avcodec_alloc_context3(m4decCodec);
  if (!m4dec) return false;
  m4dec->width = W;
  m4dec->height = H;
  m4dec->pix_fmt = AV_PIX_FMT_YUV420P;
  if (avcodec_open2(m4dec, m4decCodec, nullptr) < 0) {
    avcodec_free_context(&m4dec);
    return false;
  }

  AVFrame* yuv = av_frame_alloc();
  AVFrame* scaled = av_frame_alloc();
  AVFrame* decFrame = av_frame_alloc();
  AVPacket* m4pkt = av_packet_alloc();
  AVPacket* outPkt = av_packet_alloc();
  bool ok = yuv && scaled && decFrame && m4pkt && outPkt;
  if (ok) {
    yuv->format = AV_PIX_FMT_YUV420P;
    yuv->width = W;
    yuv->height = H;
    ok = av_frame_get_buffer(yuv, 32) >= 0;
  }

  int written = 0;
  if (ok) {
    AVCodecContext* encA = open_mpeg4_encoder(W, H, fps);
    ok = encA != nullptr &&
         stream_clip_through_mosh(inA, std::max(0.0, at), fps, encA, m4dec,
                                  writer, yuv, scaled, decFrame, m4pkt, outPkt,
                                  /*dropKeyframes=*/false, written);
    if (encA) avcodec_free_context(&encA);
  }
  if (ok && written > 0) {
    AVCodecContext* encB = open_mpeg4_encoder(W, H, fps);
    ok = encB != nullptr &&
         stream_clip_through_mosh(inB, -1.0, fps, encB, m4dec, writer, yuv,
                                  scaled, decFrame, m4pkt, outPkt,
                                  /*dropKeyframes=*/true, written);
    if (encB) avcodec_free_context(&encB);
  }
  if (ok) {
    avcodec_send_packet(m4dec, nullptr);
    while (avcodec_receive_frame(m4dec, decFrame) >= 0) {
      if (!writer.write_frame(decFrame, outPkt)) {
        ok = false;
        break;
      }
      ++written;
      av_frame_unref(decFrame);
    }
  }

  av_packet_free(&outPkt);
  av_packet_free(&m4pkt);
  av_frame_free(&decFrame);
  av_frame_free(&scaled);
  av_frame_free(&yuv);
  avcodec_free_context(&m4dec);

  ok = writer.close(ok && written > 0) && ok && written > 0;
  std::error_code e;
  if (ok) {
    std::filesystem::rename(tmp, out, e);
    if (e) ok = false;
  }
  if (!ok) std::filesystem::remove(tmp, e);
  return ok;
}

std::string mosh_file(const std::string& film, double at,
                      const std::string& with) {
  static std::mutex lock;
  // State by output path: 1 is being made, 2 is made, 3 could not be made.
  static std::map<std::string, int> asked;
  std::string key = film + "|" + with + "|" + std::to_string(at);
  for (const std::string& f : {film, with}) {
#ifdef _WIN32  // (no st_mtimespec: the file's time in 100 ns steps)
    std::error_code e;
    const auto when = std::filesystem::last_write_time(f, e);
    const auto size = std::filesystem::file_size(f, e);
    if (!e)
      key += "|" + std::to_string((long long)when.time_since_epoch().count()) +
             "." + std::to_string(size);
#else
    struct stat st{};
    if (stat(f.c_str(), &st) == 0)
      key += "|" + std::to_string(st.st_mtimespec.tv_sec) + "." +
             std::to_string(st.st_size);
#endif
  }
  const uint64_t hash = fnv1a64(key);
  const std::filesystem::path dir = cache_folder("mosh");
  char name[40];
  std::snprintf(name, sizeof name, "%016llx.mp4", (unsigned long long)hash);
  const std::string out = (dir / name).generic_string();
  std::error_code e;
  if (std::filesystem::exists(out, e)) return out;
  std::lock_guard<std::mutex> hold(lock);
  if (asked[out]) return "";
  asked[out] = 1;
  std::filesystem::create_directories(dir, e);
  std::thread([film, with, at, out] {
    const bool ok = mosh_build(film, at, with, out);
    {
      std::lock_guard<std::mutex> g(lock);
      asked[out] = ok ? 2 : 3;
    }
    if (!ok)
      std::fprintf(stderr, "the datamosh of %s could not be built\n",
                   film.c_str());
    mosh_done = true;
  }).detach();
  return "";
}

}  // namespace motolii
