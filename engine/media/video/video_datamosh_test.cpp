// Tests for in-memory FFmpeg C API datamosh (media/video_datamosh.h) and
// OpenCV 4.12 Lucas-Kanade motion flow (media/video_cv.h).
#include "media/video/video_cv.h"
#include "media/video/video_datamosh.h"

#include <gtest/gtest.h>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
}

#include <cstdint>
#include <cstring>
#include <filesystem>
#include <string>

namespace motolii {
namespace {

// Writes a small synthetic MPEG-4 MP4 video where each frame has solid YUV
// `(yVal, uVal, vVal)` and a moving bright square when `moveSquare` is true.
bool make_test_video(const std::string& path, int w, int h, int frames,
                     uint8_t yVal, uint8_t uVal, uint8_t vVal,
                     bool moveSquare) {
  AVFormatContext* fmt = nullptr;
  if (avformat_alloc_output_context2(&fmt, nullptr, "mp4", path.c_str()) < 0 ||
      !fmt)
    return false;
  const AVCodec* codec = avcodec_find_encoder(AV_CODEC_ID_MPEG4);
  if (!codec) return false;
  AVStream* st = avformat_new_stream(fmt, codec);
  AVCodecContext* enc = avcodec_alloc_context3(codec);
  enc->width = w;
  enc->height = h;
  enc->pix_fmt = AV_PIX_FMT_YUV420P;
  enc->time_base = {1, 30};
  enc->framerate = {30, 1};
  enc->gop_size = 12;
  enc->max_b_frames = 0;
  if (fmt->oformat->flags & AVFMT_GLOBALHEADER)
    enc->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;
  if (avcodec_open2(enc, codec, nullptr) < 0) return false;
  avcodec_parameters_from_context(st->codecpar, enc);
  st->time_base = enc->time_base;
  if (avio_open(&fmt->pb, path.c_str(), AVIO_FLAG_WRITE) < 0) return false;
  if (avformat_write_header(fmt, nullptr) < 0) return false;

  AVFrame* f = av_frame_alloc();
  AVPacket* pkt = av_packet_alloc();
  f->format = AV_PIX_FMT_YUV420P;
  f->width = w;
  f->height = h;
  av_frame_get_buffer(f, 32);

  auto drain = [&]() {
    while (avcodec_receive_packet(enc, pkt) >= 0) {
      av_packet_rescale_ts(pkt, enc->time_base, st->time_base);
      pkt->stream_index = st->index;
      av_interleaved_write_frame(fmt, pkt);
      av_packet_unref(pkt);
    }
  };
  for (int i = 0; i < frames; ++i) {
    av_frame_make_writable(f);
    for (int y = 0; y < h; ++y)
      std::memset(f->data[0] + y * f->linesize[0], yVal, (size_t)w);
    for (int y = 0; y < h / 2; ++y) {
      std::memset(f->data[1] + y * f->linesize[1], uVal, (size_t)(w / 2));
      std::memset(f->data[2] + y * f->linesize[2], vVal, (size_t)(w / 2));
    }
    if (moveSquare) {
      const int bx = (i * 8) % (w - 32);
      for (int y = 16; y < 48; ++y)
        std::memset(f->data[0] + y * f->linesize[0] + bx, 235, 32);
    }
    f->pts = i;
    avcodec_send_frame(enc, f);
    drain();
  }
  avcodec_send_frame(enc, nullptr);
  drain();
  av_write_trailer(fmt);
  av_packet_free(&pkt);
  av_frame_free(&f);
  avcodec_free_context(&enc);
  avio_closep(&fmt->pb);
  avformat_free_context(fmt);
  return true;
}

TEST(VideoDatamosh, BuildsPlayableMp4InMemoryWithoutShell) {
  const auto dir = std::filesystem::temp_directory_path() / "motolii_mosh_test";
  std::error_code e;
  std::filesystem::create_directories(dir, e);
  const std::string a = (dir / "a.mp4").string();
  const std::string b = (dir / "b.mp4").string();
  const std::string out = (dir / "out.mp4").string();
  std::filesystem::remove(out, e);

  ASSERT_TRUE(make_test_video(a, 160, 120, 15, 80, 90, 220, false));
  ASSERT_TRUE(make_test_video(b, 128, 96, 15, 180, 200, 60, true));

  ASSERT_TRUE(mosh_build(a, 0.25, b, out));
  ASSERT_TRUE(std::filesystem::exists(out, e));
  EXPECT_GT(std::filesystem::file_size(out, e), 1000u);

  // Verify the output MP4 decodes cleanly and carries frames from both clips.
  AVFormatContext* fmt = nullptr;
  ASSERT_EQ(avformat_open_input(&fmt, out.c_str(), nullptr, nullptr), 0);
  ASSERT_GE(avformat_find_stream_info(fmt, nullptr), 0);
  const int vs =
      av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
  ASSERT_GE(vs, 0);
  EXPECT_EQ(fmt->streams[vs]->codecpar->width, 160);
  EXPECT_EQ(fmt->streams[vs]->codecpar->height, 120);

  const AVCodec* decC =
      avcodec_find_decoder(fmt->streams[vs]->codecpar->codec_id);
  ASSERT_NE(decC, nullptr);
  AVCodecContext* dec = avcodec_alloc_context3(decC);
  avcodec_parameters_to_context(dec, fmt->streams[vs]->codecpar);
  ASSERT_EQ(avcodec_open2(dec, decC, nullptr), 0);
  AVPacket* pkt = av_packet_alloc();
  AVFrame* fr = av_frame_alloc();
  int decoded = 0;
  while (av_read_frame(fmt, pkt) >= 0) {
    if (pkt->stream_index == vs && avcodec_send_packet(dec, pkt) >= 0) {
      while (avcodec_receive_frame(dec, fr) >= 0) {
        ++decoded;
        av_frame_unref(fr);
      }
    }
    av_packet_unref(pkt);
  }
  avcodec_send_packet(dec, nullptr);
  while (avcodec_receive_frame(dec, fr) >= 0) {
    ++decoded;
    av_frame_unref(fr);
  }
  EXPECT_GE(decoded, 18);

  av_frame_free(&fr);
  av_packet_free(&pkt);
  avcodec_free_context(&dec);
  avformat_close_input(&fmt);
  std::filesystem::remove_all(dir, e);
}

TEST(VideoCv, LucasKanadeDetectsSmoothBlobMotion) {
  const int w = 128, h = 128;
  auto draw_disc = [&](int cx, int cy, int rad) {
    std::vector<uint8_t> rgba((size_t)w * (size_t)h * 4u, 0u);
    for (int y = 0; y < h; ++y) {
      for (int x = 0; x < w; ++x) {
        const int dx = x - cx, dy = y - cy;
        if (dx * dx + dy * dy <= rad * rad) {
          const size_t o = ((size_t)y * (size_t)w + (size_t)x) * 4u;
          rgba[o + 0] = 0;
          rgba[o + 1] = 230;
          rgba[o + 2] = 255;
          rgba[o + 3] = 255;
        }
      }
    }
    return rgba;
  };
  const auto f1 = draw_disc(56, 64, 24);
  const auto f2 = draw_disc(64, 64, 24);  // shifted +8 px right
  const CvFlowGrid flow = cv_motion_flow(f1.data(), f2.data(), w, h, 4, 4);
  ASSERT_EQ(flow.vectors.size(), 16u);
  double sumVx = 0.0, sumAbsVy = 0.0;
  for (const auto& [vx, vy] : flow.vectors) {
    sumVx += vx;
    sumAbsVy += std::fabs(vy);
  }
  EXPECT_GT(sumVx, 0.01);
  EXPECT_LT(sumAbsVy, sumVx * 0.5);
}

}  // namespace
}  // namespace motolii
