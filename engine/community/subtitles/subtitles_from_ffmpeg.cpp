// subtitles_format and subtitles_as_ass: FFmpeg's own probe, demuxers,
// decoders, ASS encoder and ASS muxer, in the steps fftools takes for
// `ffmpeg -i in.srt out.ass` (do_subtitle_out and enc_open in
// fftools/ffmpeg_enc.c of FFmpeg 8).
#include <algorithm>
#include <cstring>
#include <vector>

#include "community/subtitles/subtitles.h"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
}

namespace motolii {
namespace {

// The text as a file FFmpeg reads from memory.
struct Reading {
  const std::string& text;
  size_t at = 0;
};
int read_more(void* opaque, uint8_t* to, int most) {
  Reading& r = *(Reading*)opaque;
  const int n = (int)std::min<size_t>(most, r.text.size() - r.at);
  if (n <= 0) return AVERROR_EOF;
  std::memcpy(to, r.text.data() + r.at, n), r.at += n;
  return n;
}

// The demuxer FFmpeg's probe names for `text`, when it is sure enough
// (AVPROBE_SCORE_MAX / 4: LRC is told at 40 of 100 by lrc_probe in
// libavformat/lrcdec.c; JavaScript never above 2).
const AVInputFormat* probed(const std::string& text) {
  std::vector<uint8_t> head(
      text.begin(), text.begin() + std::min<size_t>(text.size(), 1 << 16));
  head.resize(head.size() + AVPROBE_PADDING_SIZE, 0);
  AVProbeData pd{};
  pd.buf = head.data(), pd.buf_size = (int)(head.size() - AVPROBE_PADDING_SIZE),
  pd.filename = "";
  int score = 0;
  const AVInputFormat* f = av_probe_input_format3(&pd, 1, &score);
  return score >= AVPROBE_SCORE_MAX / 4 ? f : nullptr;
}

// The text opened by FFmpeg with its first subtitle stream, or nullptr.
struct Opened {
  Reading reading;
  AVIOContext* io = nullptr;
  AVFormatContext* in = nullptr;
  int stream = -1;
  Opened(const std::string& text) : reading{text} {
    const AVInputFormat* f = probed(text);
    if (!f) return;
    auto* buf = static_cast<uint8_t*>(av_malloc(4096));
    if (!buf) return;
    io = avio_alloc_context(buf, 4096, 0, &reading, read_more, nullptr,
                            nullptr);
    if (!io) {
      av_free(buf);
      return;
    }
    in = avformat_alloc_context();
    if (!in) return;
    in->pb = io;
    if (avformat_open_input(&in, "", f, nullptr) < 0) return;
    for (unsigned i = 0; i < in->nb_streams; ++i)
      if (in->streams[i]->codecpar->codec_type == AVMEDIA_TYPE_SUBTITLE) {
        stream = (int)i;
        break;
      }
  }
  ~Opened() {
    avformat_close_input(&in);
    if (io) av_freep(&io->buffer), avio_context_free(&io);
  }
};

}  // namespace

std::string subtitles_format(const std::string& text) {
  Opened o(text);
  return o.stream < 0 ? "" : o.in->iformat->name;
}

std::string subtitles_as_ass(const std::string& text) {
  Opened o(text);
  if (o.stream < 0) return "";
  const AVStream* from = o.in->streams[o.stream];
  if (from->codecpar->codec_id == AV_CODEC_ID_ASS &&
      !std::strcmp(o.in->iformat->name, "ass"))
    return text;
  const AVCodec* decoder = avcodec_find_decoder(from->codecpar->codec_id);
  const AVCodec* encoder = avcodec_find_encoder(AV_CODEC_ID_ASS);
  AVCodecContext* dec = decoder ? avcodec_alloc_context3(decoder) : nullptr;
  AVCodecContext* enc = encoder ? avcodec_alloc_context3(encoder) : nullptr;
  AVFormatContext* out = nullptr;
  std::string ass;
  uint8_t* written = nullptr;
  if (!dec || !enc || avcodec_parameters_to_context(dec, from->codecpar) < 0 ||
      (dec->pkt_timebase = from->time_base,
       avcodec_open2(dec, decoder, nullptr)) < 0)
    goto done;
  // The decoder's [Script Info] and [V4+ Styles] become the encoder's
  // (enc_open), and subtitles are encoded in AV_TIME_BASE units.
  if (dec->subtitle_header && dec->subtitle_header_size > 0) {
    enc->subtitle_header =
        (uint8_t*)av_mallocz((size_t)dec->subtitle_header_size + 1);
    if (!enc->subtitle_header) goto done;
    std::memcpy(enc->subtitle_header, dec->subtitle_header,
                (size_t)dec->subtitle_header_size);
    enc->subtitle_header_size = dec->subtitle_header_size;
  }
  enc->time_base = AV_TIME_BASE_Q;
  if (avcodec_open2(enc, encoder, nullptr) < 0 ||
      avformat_alloc_output_context2(&out, nullptr, "ass", nullptr) < 0)
    goto done;
  {
    AVStream* to = avformat_new_stream(out, nullptr);
    if (!to || avcodec_parameters_from_context(to->codecpar, enc) < 0)
      goto done;
    to->time_base = AV_TIME_BASE_Q;
    if (avio_open_dyn_buf(&out->pb) < 0 ||
        avformat_write_header(out, nullptr) < 0)
      goto done;
    AVPacket* pkt = av_packet_alloc();
    if (!pkt) goto done;
    std::vector<uint8_t> said(1 << 16);
    constexpr size_t kMaxSubtitleBuf = 4u << 20;
    while (av_read_frame(o.in, pkt) >= 0) {
      AVSubtitle sub{};
      int got = 0;
      // Negative packet duration wraps to uint32_t inside avcodec_decode_subtitle2.
      if (pkt->duration < 0) pkt->duration = 0;
      if (pkt->stream_index == o.stream &&
          avcodec_decode_subtitle2(dec, &sub, &got, pkt) >= 0 && got &&
          sub.pts != AV_NOPTS_VALUE) {
        // start_display_time is required to be 0 (do_subtitle_out).
        sub.pts +=
            av_rescale_q(sub.start_display_time, {1, 1000}, AV_TIME_BASE_Q);
        sub.end_display_time = sub.end_display_time > sub.start_display_time
                                   ? sub.end_display_time - sub.start_display_time
                                   : 0;
        sub.start_display_time = 0;
        int n =
            avcodec_encode_subtitle(enc, said.data(), (int)said.size(), &sub);
        while (n == AVERROR_BUFFER_TOO_SMALL && said.size() < kMaxSubtitleBuf) {
          said.resize(std::min(said.size() * 2, kMaxSubtitleBuf));
          n = avcodec_encode_subtitle(enc, said.data(), (int)said.size(), &sub);
        }
        if (n > 0) {
          AVPacket* one = av_packet_alloc();
          if (one && av_new_packet(one, n) >= 0) {
            std::memcpy(one->data, said.data(), (size_t)n);
            one->pts = one->dts =
                av_rescale_q(sub.pts, AV_TIME_BASE_Q, to->time_base);
            one->duration =
                av_rescale_q(sub.end_display_time, {1, 1000}, to->time_base);
            av_interleaved_write_frame(out, one);
          }
          av_packet_free(&one);
        }
      }
      if (got) avsubtitle_free(&sub);
      av_packet_unref(pkt);
    }
    av_packet_free(&pkt);
    av_write_trailer(out);
    const int size = avio_close_dyn_buf(out->pb, &written);
    out->pb = nullptr;
    if (size > 0 && written) ass.assign((const char*)written, (size_t)size);
    if (written) av_free(written);
  }
done:
  if (out) {
    if (out->pb) {
      uint8_t* leaked = nullptr;
      avio_close_dyn_buf(out->pb, &leaked);
      if (leaked) av_free(leaked);
      out->pb = nullptr;
    }
    avformat_free_context(out);
  }
  avcodec_free_context(&enc), avcodec_free_context(&dec);
  return ass;
}

}  // namespace motolii
