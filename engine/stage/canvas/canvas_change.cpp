// Changing a live canvas: trimming its path, bending it, updating strokes,
// choosing Lottie slots, lighting MIDI roll notes, and replacing text words.
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <vector>

#include "base/hash.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/canvas_vector.h"
#include "stage/canvas/path_operations.h"

namespace motolii {

using filament::math::float3;

namespace {

uint64_t hash_tvg_path(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                       const tvg::Point* pts, uint32_t ptsCnt) {
  uint64_t h = fnv1a64(&cmdsCnt, sizeof cmdsCnt);
  h = fnv1a64(&ptsCnt, sizeof ptsCnt, h);
  if (cmds && cmdsCnt)
    h = fnv1a64(cmds, (size_t)cmdsCnt * sizeof(tvg::PathCommand), h);
  if (pts && ptsCnt) h = fnv1a64(pts, (size_t)ptsCnt * sizeof(tvg::Point), h);
  return h;
}

void put_tvg_path(tvg::Shape* s, const std::vector<tvg::PathCommand>& c,
                  const std::vector<tvg::Point>& p) {
  s->reset();
  s->appendPath(c.data(), (uint32_t)c.size(), p.data(), (uint32_t)p.size());
}

}  // namespace

void trim_at(Stage&, Canvas2D* d, float cut, float begin, float offset) {
  const float3 is{cut, begin, offset};
  if (!d || !d->shape || !d->vector || is == d->trimmed) return;
  d->trimmed = is;
  vector_sync_trim(d, is);
}

void bend_at(Stage& s, Canvas2D* d, float round, float bloat, float zigzag,
             float ridges, float smooth, float offset,
             const std::vector<PathOpStep>& steps, const Canvas2D::Other* join,
             const Canvas2D::Other* morph, const Canvas2D::Other* trace) {
  const float normRidges = zigzag != 0.f ? ridges : 0.f;
  const float normSmooth = zigzag != 0.f ? smooth : 0.f;
  const std::array<float, 12> is{round,      bloat,      zigzag, normRidges,
                                 normSmooth, offset,     0.f,    0.f,
                                 0.f,        0.f,        0.f,    0.f};
  if (!d || !d->shape || !d->vector) return;
  Canvas2D::Other effJoin = join ? *join : d->joined;
  Canvas2D::Other effMorph = morph ? *morph : d->morphed;
  Canvas2D::Other effTrace = trace ? *trace : d->traced;
  if (effJoin.how < 0 || effJoin.by.empty()) effJoin = {};
  if (effMorph.much <= 0.f || effMorph.by.empty()) effMorph = {};
  if (effTrace.by.empty()) effTrace = {};
  if (d->plain.empty() && effTrace.by.empty()) return;
  if (is == d->bent && steps == d->bentSteps && effJoin == d->joined &&
      effMorph == d->morphed && effTrace == d->traced)
    return;
  d->bent = is;
  d->bentSteps = steps;
  d->joined = effJoin;
  d->morphed = effMorph;
  d->traced = effTrace;
  const float high = d->plainHigh, side = d->plainSide;
  const std::vector<tvg::PathCommand>& baseBy =
      effTrace.by.empty() ? d->plain : effTrace.by;
  const std::vector<tvg::Point>& baseAt =
      effTrace.by.empty() ? d->plainAt : effTrace.at;
  if (!steps.empty()) {
    apply_path_steps(d->shape, baseBy, baseAt, steps, side, high, d->fine);
  } else {
    std::vector<PathOpStep> legacy;
    if (is[0] > 0.f) legacy.push_back({0, is[0], 0.f, 0.f});
    if (is[1] != 0.f) legacy.push_back({1, is[1], 0.f, 0.f});
    if (is[2] != 0.f) legacy.push_back({2, is[2], is[3], is[4]});
    if (is[5] != 0.f) legacy.push_back({3, is[5], 0.f, 0.f});
    apply_path_steps(d->shape, baseBy, baseAt, legacy, side, high, d->fine);
  }
  if (effMorph.much > 0.f) {
    const tvg::PathCommand* curBy = nullptr;
    const tvg::Point* curAt = nullptr;
    uint32_t curByCnt = 0, curAtCnt = 0;
    d->shape->path(&curBy, &curByCnt, &curAt, &curAtCnt);
    const uint64_t hA = hash_tvg_path(curBy, curByCnt, curAt, curAtCnt);
    const uint64_t hB = hash_tvg_path(
        effMorph.by.data(), (uint32_t)effMorph.by.size(), effMorph.at.data(),
        (uint32_t)effMorph.at.size());
    if (!d->morphCache.valid || d->morphCache.hashA != hA ||
        d->morphCache.hashB != hB) {
      d->morphCache.prepared = sk_morph_prepare(
          curBy, curByCnt, curAt, curAtCnt, effMorph.by.data(),
          (uint32_t)effMorph.by.size(), effMorph.at.data(),
          (uint32_t)effMorph.at.size());
      d->morphCache.hashA = hA;
      d->morphCache.hashB = hB;
      d->morphCache.valid = true;
    }
    const PreparedMorph& prep = d->morphCache.prepared;
    std::vector<tvg::PathCommand> c;
    std::vector<tvg::Point> p;
    if (effMorph.how > 1) {
      std::vector<tvg::PathCommand> all;
      std::vector<tvg::Point> at;
      const size_t perStepCmds =
          prep.contours.size() * (size_t)(PreparedMorph::kSamples + 1);
      const size_t perStepPts =
          prep.contours.size() * (size_t)PreparedMorph::kSamples;
      all.reserve(perStepCmds * (size_t)effMorph.how);
      at.reserve(perStepPts * (size_t)effMorph.how);
      for (int k = 0; k < effMorph.how; ++k) {
        if (sk_morph_eval(prep, (float)k / (float)(effMorph.how - 1), c, p)) {
          all.insert(all.end(), c.begin(), c.end());
          at.insert(at.end(), p.begin(), p.end());
        }
      }
      if (!all.empty()) put_tvg_path(d->shape, all, at);
    } else if (sk_morph_eval(prep, std::min(effMorph.much, 1.f), c, p)) {
      put_tvg_path(d->shape, c, p);
    }
  }
  if (effJoin.how >= 0) {
    const tvg::PathCommand* curBy = nullptr;
    const tvg::Point* curAt = nullptr;
    uint32_t curByCnt = 0, curAtCnt = 0;
    d->shape->path(&curBy, &curByCnt, &curAt, &curAtCnt);
    std::vector<tvg::PathCommand> c;
    std::vector<tvg::Point> p;
    sk_op(effJoin.how, curBy, curByCnt, curAt, curAtCnt, effJoin.by.data(),
          (uint32_t)effJoin.by.size(), effJoin.at.data(),
          (uint32_t)effJoin.at.size(), c, p);
    if (c.empty())
      d->shape->reset();
    else
      put_tvg_path(d->shape, c, p);
  }
  ++d->outlineRev;
  // A shape bent to more than 64 times the size of its image is not drawn.
  float gx = 0.f, gy = 0.f, gw = 0.f, gh = 0.f;
  bool clipped64x = false;
  if (d->shape->bounds(&gx, &gy, &gw, &gh) == tvg::Result::Success &&
      std::isfinite(gw) && std::isfinite(gh) &&
      !(std::max(gw, gh) < 64.f * std::max(1.f, d->canvasHigh))) {
    d->shape->reset();
    clipped64x = true;
  }
  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  if (!clipped64x) d->shape->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
  vector_sync_path(s, d, cmds, cmdsCnt, pts, ptsCnt);
}

void stroke_at(Stage& s, Canvas2D* d, float primaryW,
               const std::vector<float>& rimW) {
  if (!d || !d->shape || !d->vector || d->strokeScale <= 0.f) return;
  const float effPrimary = d->fx.hasEdge ? primaryW : 0.f;
  if (d->livePrimaryStroke == effPrimary && d->liveRimStrokes == rimW) return;
  d->livePrimaryStroke = effPrimary;
  d->liveRimStrokes = rimW;
  vector_sync_strokes(s, d, effPrimary, rimW);
}

void slots_at(Stage&, Canvas2D* d, const std::string& slots) {
  if (!d->lottie || slots == d->slots) return;
  d->slots = slots;
  if (d->slotsId) d->lottie->del(d->slotsId), d->slotsId = 0;
  if (!slots.empty() && (d->slotsId = d->lottie->gen(slots.c_str())))
    d->lottie->apply(d->slotsId);
  // Draw the current frame again.
  d->shownAt = -1;
  d->targetAt = -1;
  if (d->vector) vector_mark_dirty(d);
}

void lit_at(Stage&, Canvas2D* d, const std::vector<float>& lit,
            const std::vector<tvg::Matrix>& moves, float3 colour) {
  if (!d || !d->vector ||
      (lit == d->lit && moves.size() == d->moves.size() &&
       std::equal(moves.begin(), moves.end(), d->moves.begin(),
                  [](const tvg::Matrix& a, const tvg::Matrix& b) {
                    return !std::memcmp(&a, &b, sizeof a);
                  })))
    return;
  d->lit = lit, d->moves = moves;
  vector_sync_midi_lit(d, lit, moves, colour);
}

namespace {
bool ignored_lacks_cp(uint32_t u) {
  return u <= 0x20 || (u >= 0x7fu && u <= 0xa0u) ||
         (u >= 0x200bu && u <= 0x200fu) || u == 0xfeffu ||
         (u >= 0xfe00u && u <= 0xfe0fu);
}

// Decodes next UTF-8 codepoint at `i`, advancing `i`. Returns false on invalid bytes.
bool next_utf8(const std::string& s, size_t& i, uint32_t& cp) {
  const unsigned char b0 = (unsigned char)s[i];
  if (b0 < 0x80u) {
    cp = b0;
    i += 1;
    return true;
  }
  if ((b0 & 0xe0u) == 0xc0u && i + 1 < s.size()) {
    const unsigned char b1 = (unsigned char)s[i + 1];
    if ((b1 & 0xc0u) != 0x80u) return false;
    cp = ((uint32_t)(b0 & 0x1fu) << 6) | (uint32_t)(b1 & 0x3fu);
    if (cp < 0x80u) return false;
    i += 2;
    return true;
  }
  if ((b0 & 0xf0u) == 0xe0u && i + 2 < s.size()) {
    const unsigned char b1 = (unsigned char)s[i + 1];
    const unsigned char b2 = (unsigned char)s[i + 2];
    if ((b1 & 0xc0u) != 0x80u || (b2 & 0xc0u) != 0x80u) return false;
    cp = ((uint32_t)(b0 & 0x0fu) << 12) | ((uint32_t)(b1 & 0x3fu) << 6) |
         (uint32_t)(b2 & 0x3fu);
    if (cp < 0x800u || (cp >= 0xd800u && cp <= 0xdfffu)) return false;
    i += 3;
    return true;
  }
  if ((b0 & 0xf8u) == 0xf0u && i + 3 < s.size()) {
    const unsigned char b1 = (unsigned char)s[i + 1];
    const unsigned char b2 = (unsigned char)s[i + 2];
    const unsigned char b3 = (unsigned char)s[i + 3];
    if ((b1 & 0xc0u) != 0x80u || (b2 & 0xc0u) != 0x80u ||
        (b3 & 0xc0u) != 0x80u)
      return false;
    cp = ((uint32_t)(b0 & 0x07u) << 18) | ((uint32_t)(b1 & 0x3fu) << 12) |
         ((uint32_t)(b2 & 0x3fu) << 6) | (uint32_t)(b3 & 0x3fu);
    if (cp < 0x10000u || cp > 0x10ffffu) return false;
    i += 4;
    return true;
  }
  return false;
}

bool all_known_in_font(const Canvas2D* d, const std::string& words) {
  for (size_t i = 0; i < words.size();) {
    uint32_t cp = 0;
    if (!next_utf8(words, i, cp)) return false;
    if (ignored_lacks_cp(cp)) continue;
    if (cp < 128u) {
      if ((d->textKnownAscii[cp >> 6] & (1ull << (cp & 63u))) == 0ull)
        return false;
    } else if (!std::binary_search(d->textKnownWide.begin(),
                                   d->textKnownWide.end(), cp)) {
      return false;
    }
  }
  return true;
}

void record_known_in_font(Canvas2D* d, const std::string& words) {
  for (size_t i = 0; i < words.size();) {
    uint32_t cp = 0;
    if (!next_utf8(words, i, cp)) return;
    if (ignored_lacks_cp(cp)) continue;
    if (cp < 128u) {
      d->textKnownAscii[cp >> 6] |= (1ull << (cp & 63u));
    } else if (d->textKnownWide.size() < 512u) {
      auto it = std::lower_bound(d->textKnownWide.begin(),
                                 d->textKnownWide.end(), cp);
      if (it == d->textKnownWide.end() || *it != cp)
        d->textKnownWide.insert(it, cp);
    }
  }
}
}  // namespace

bool words_at(Stage&, Canvas2D* d, const std::string& words) {
  if (!d || !d->retype || !d->vector || d->outgrown) return false;
  if (words == d->words) return true;
  const int curGen = files_changed().load(std::memory_order_acquire);
  if (d->textKnownGen != curGen) {
    d->textKnownAscii = {0, 0};
    d->textKnownWide.clear();
    d->textKnownGen = curGen;
  }
  // The font lacks a letter. The text is made again with the fallback font.
  if (!all_known_in_font(d, words)) {
    if (!type_lacks(d->textFont, words).empty()) return false;
    record_known_in_font(d, words);
  }
  d->words = words;
  d->retype(words);
  return true;
}

}  // namespace motolii
