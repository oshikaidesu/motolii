#ifndef MOTOLII_MEDIA_VIDEO_DATAMOSH_H_
#define MOTOLII_MEDIA_VIDEO_DATAMOSH_H_

// Datamosh done in-memory on MPEG-4 part 2 compressed packets via linked FFmpeg
// libraries (libavformat/libavcodec/libswscale), with no external CLI calls.
// `film` is encoded up to `at` seconds, then `with` is encoded at the same size
// and rate with its keyframes dropped and its P-frames fed directly into the
// continuing MPEG-4 decoder so motion vectors from `with` smear the last image
// of `film`. The decoded result is saved once into
// ~/Library/Caches/Motolii/mosh/<hash>.mp4 on a background thread.

#include <atomic>
#include <string>

namespace motolii {

// Set when a datamosh file has been made since the last time it was asked for.
// The canvas then has to be rebuilt to match; see motolii.mm.
extern std::atomic<bool> mosh_done;

// Synchronously builds the datamoshed MP4 at `out` from `film` (up to `at`
// seconds) and `with`. Returns true on success.
bool mosh_build(const std::string& film, double at, const std::string& with,
                const std::string& out);

// Returns the path of the datamoshed video made of `film` up to `at` seconds,
// followed by the motion of `with` applied to it. Returns "" until the file
// exists, and the first such call starts making it. Also returns "" if it could
// not be made.
std::string mosh_file(const std::string& film, double at,
                      const std::string& with);

}  // namespace motolii

#endif  // MOTOLII_MEDIA_VIDEO_DATAMOSH_H_
