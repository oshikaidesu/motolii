#ifndef MOTOLII_MEDIA_VIDEO_FRAMES_FOR_SCRIPTS_H_
#define MOTOLII_MEDIA_VIDEO_FRAMES_FOR_SCRIPTS_H_

// Reads the frames of a video one after another on the CPU, at a small size,
// for a script to read. Uses GStreamer's appsink, which pulls samples as in the
// GStreamer tutorial "Short-cutting the pipeline". video_layer.h keeps a video
// on the GPU, whereas a script asks for numbers.

#include <cstdint>
#include <string>
#include <vector>

struct _GstElement;
typedef struct _GstElement GstElement;
struct _GstAppSink;
typedef struct _GstAppSink GstAppSink;

namespace motolii {

// A GStreamer pipeline that decodes a video file to RGBA frames at 60 fps and
// hands them out one by one.
struct FilmRead {
  GstElement* reader = nullptr;
  GstAppSink* out = nullptr;
  int w = 0, h = 0;
  // The frame read last, as RGBA. At the end of the video it stays as the last
  // frame.
  std::vector<uint8_t> last;
  // Which frame `last` holds, in sixtieths of a second of the file; -1 before
  // the first.
  long frame = -1;
  double duration = -1.0;
  FilmRead() = default;
  FilmRead(const FilmRead&) = delete;
  FilmRead& operator=(const FilmRead&) = delete;
  ~FilmRead();
  // The folder of the images that the script came with; see
  // document/scripts/import_adapter.h.
  std::string beside;
  // Opens `file` and reads its first frame. `wide` is the frame width in
  // pixels, or 0 for the size of the video. Returns false if the pipeline
  // cannot be made or no frame arrives.
  bool open(const std::string& file, int wide);
  // Reads the next frame, 1/60 s later, into `last`. Returns true if `last`
  // holds a frame. At the end of the video or after a 5 s wait with no frame,
  // the previous frame is kept.
  bool next();
  // Makes `last` the frame at `seconds` of the file, whatever was read before:
  // the same time gives the same frame. Up to a second ahead of the frame held
  // is read on, as playing and exporting ask; any other time is sought, flushed
  // and accurate (GST_SEEK_FLAG_ACCURATE), as video_layer.cpp seeks. Returns
  // false, and `last` is not to be read, when no frame comes for that time.
  bool at(double seconds);
};

// Releases the GStreamer reader/appsink held by `fr` without invoking ~FilmRead.
void film_read_close_impl(FilmRead* fr);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_VIDEO_FRAMES_FOR_SCRIPTS_H_
