#include "document/scripts/expressions.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <filesystem>
#include <map>
#include <string>
#include <vector>

#include "community/css/css.h"
#include "community/isf/isf.h"
#include "community/quickjs/script.h"
#include "community/script_runner/script_runner.h"
#include "document/document.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/scripts/script_reads.h"
#include "document/scripts/scripts.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace {

std::vector<std::string> host_fx_expanded(Doc& d, int layer) {
  const DocEvalHost& eval = doc_eval_host();
  if (!eval.fx_list || !eval.fx_expand) return {};
  return eval.fx_expand(eval.fx_list(d, layer, false));
}

double host_literal(Doc& d, int layer, const char* literal, double at,
                    double otherwise) {
  const auto fn = doc_eval_host().literal;
  return fn ? fn(d, layer, literal, at, otherwise)
            : doc_number(d, layer, literal, at, otherwise);
}

const std::string& host_literal_word(Doc& d, int layer, const char* literal) {
  const auto fn = doc_eval_host().literal_word;
  return fn ? fn(d, layer, literal) : doc_word_ref(d, layer, literal);
}

}  // namespace

bool doc_expression(Doc& d, const std::string& file) {
  const std::filesystem::path ext =
      std::filesystem::path(fx_source(file)).extension();
  // A CSS page moves the letters of a split text (doc_css_lay).
  if (ext == ".css") return true;
  if (ext != ".js") return false;
  const DocScript* sc = doc_script_of(d, file);
  return sc && sc->run && sc->run->lays();
}

std::vector<std::string> doc_fx_drawn(Doc& d, std::vector<std::string> list) {
  std::erase_if(list,
                [&](const std::string& w) { return doc_expression(d, w); });
  return list;
}

std::vector<DocScript*> doc_expressions_fx(Doc& d, int layer) {
  std::vector<DocScript*> all;
  if (layer != 0)
    for (const std::string& file : host_fx_expanded(d, layer))
      if (doc_expression(d, file))
        if (DocScript* sc = doc_script_of(d, file);
            sc && (sc->run ? sc->run->ok() : !sc->css.empty()))
          all.push_back(sc);
  return all;
}

std::vector<DocScript*> doc_expressions_on(Doc& d, int layer) {
  std::vector<DocScript*> all;
  if (DocScript* sc = doc_script_of(d, host_literal_word(d, layer, "script"));
      sc && sc->run && sc->run->ok())
    all.push_back(sc);
  for (DocScript* sc : doc_expressions_fx(d, layer)) all.push_back(sc);
  return all;
}

std::vector<DocOwnedScript> doc_expressions_placed(Doc& d, int layer) {
  std::vector<DocOwnedScript> all;
  if (layer <= 0 || doc_group_is_each(d, layer)) return all;
  for (DocScript* sc : doc_expressions_on(d, layer))
    all.push_back({layer, sc});
  for (const int group : doc_each_groups_for(d, layer))
    for (DocScript* sc : doc_expressions_on(d, group))
      all.push_back({group, sc});
  return all;
}

std::string doc_macro_adds(Doc& d, int layer, const char* name, double at,
                           double* adds) {
  *adds = 0;
  for (DocScript* sc : doc_expressions_on(d, layer))
    for (size_t i = 0; i < sc->parameters.size(); ++i)
      if (sc->names[i] == name && !sc->parameters[i].by.empty())
        for (size_t j = 0; j < sc->parameters.size(); ++j)
          if (sc->parameters[j].name == sc->parameters[i].by) {
            const ScriptParameter& macro = sc->parameters[j];
            const double v =
                doc_number(d, layer, sc->names[j].c_str(), at, macro.usual);
            for (const ScriptParameter::Turned& t : macro.turns)
              if (t.name == sc->parameters[i].name)
                *adds = (t.high - t.low) * (v - macro.usual);
            return macro.label;
          }
  return "";
}

std::string doc_macro_over(Doc& d, int layer, const char* name, double at,
                           double* is) {
  double adds = 0;
  const std::string by = doc_macro_adds(d, layer, name, at, &adds);
  return *is += adds, by;
}

double doc_macro_own(Doc& d, int layer, const char* name, double at,
                     double is) {
  double adds = 0;
  return doc_macro_adds(d, layer, name, at, &adds), is - adds;
}

namespace {
// Composes copy `o` onto copy `c`. This is how a layer's own placement applies
// to its script's copy (doc_place): positions and rotations add, sizes, scales
// and opacity multiply, and a color set by `o` replaces the color of `c`.
// Matrices multiply, `o`'s applied first.
void doc_expression_over(ScriptCopy& c, const ScriptCopy& o) {
  double m[16] = {};
  for (int col = 0; col < 4; ++col)
    for (int row = 0; row < 4; ++row)
      for (int k = 0; k < 4; ++k)
        m[col * 4 + row] += c.matrix[k * 4 + row] * o.matrix[col * 4 + k];
  std::copy(m, m + 16, c.matrix);
  c.x += o.x, c.y += o.y, c.z += o.z, c.rotate += o.rotate,
      c.rotate_x += o.rotate_x, c.rotate_y += o.rotate_y;
  c.size *= o.size, c.scale_x *= o.scale_x, c.scale_y *= o.scale_y,
      c.scale_z *= o.scale_z, c.opacity *= o.opacity;
  if (o.colour >= 0) c.colour = o.colour;
  // A rigid body's values: what a later file says replaces, forces/impulses/
  // torques add.
  if (o.mass >= 0) c.mass = o.mass;
  if (!std::isnan(o.gravity_factor)) c.gravity_factor = o.gravity_factor;
  if (!std::isnan(o.restitution)) c.restitution = o.restitution;
  if (!std::isnan(o.friction)) c.friction = o.friction;
  if (!std::isnan(o.linear_damping)) c.linear_damping = o.linear_damping;
  if (!std::isnan(o.angular_damping)) c.angular_damping = o.angular_damping;
  if (!std::isnan(o.vel_x)) c.vel_x = o.vel_x;
  if (!std::isnan(o.vel_y)) c.vel_y = o.vel_y;
  if (!std::isnan(o.vel_z)) c.vel_z = o.vel_z;
  if (!std::isnan(o.inherit_vel)) c.inherit_vel = o.inherit_vel;
  if (o.physics_shape != 0) c.physics_shape = o.physics_shape;
  if (o.physics_3d) c.physics_3d = true;
  c.force_x += o.force_x, c.force_y += o.force_y, c.force_z += o.force_z;
  c.impulse_x += o.impulse_x, c.impulse_y += o.impulse_y,
      c.impulse_z += o.impulse_z;
  c.torque_x += o.torque_x, c.torque_y += o.torque_y, c.torque_z += o.torque_z;
}

// Builds `:root { --var: val; }` overrides from every CSS custom-property
// parameter on `sc` at time `clock`.
void doc_css_var_overrides(Doc& d, int layer, const DocScript& sc, double clock,
                           std::string* outCss, std::string* outKey) {
  std::string varOverrides, varKeyPart;
  for (size_t i = 0; i < sc.parameters.size(); ++i) {
    const ScriptParameter& p0 = sc.parameters[i];
    if (p0.label.size() < 2 || p0.label[0] != '-' || p0.label[1] != '-')
      continue;
    const double v = doc_number(d, layer, sc.names[i].c_str(), clock, p0.usual);
    const std::string numText = std::to_string(v);
    varOverrides += p0.label + ": " + numText + p0.unit + "; ";
    varKeyPart += p0.label + "=" + numText + ";";
  }
  *outCss =
      varOverrides.empty() ? sc.css : ":root { " + varOverrides + "} " + sc.css;
  *outKey = std::move(varKeyPart);
}

std::vector<ScriptCopy> doc_css_group_lay(Doc& d, int group, DocScript& sc,
                                          int n, double said, double clock,
                                          double px);

// Measures a child's live CSS pixel extent (including Signal/Keyframe scale and nested groups).
void css_child_size_px(Doc& d, int k, double said, double clock, double px,
                       float* outW, float* outH, int depth = 0) {
  const double sz = std::fabs(doc_number(d, k, "size", said, 1));
  const double sx = std::fabs(doc_number(d, k, "scale_x", said, 1));
  const double sy = std::fabs(doc_number(d, k, "scale_y", said, 1));
  if (depth < 4 && doc_word(d, k, "shape") == "null") {
    std::vector<int> subKids;
    for (const int t : doc_laid(d))
      if (t != k && (int)host_literal(d, t, "parent", 0, 0) == k)
        subKids.push_back(t);
    if (!subKids.empty()) {
      std::vector<ScriptCopy> subLaid;
      for (DocScript* subSc : doc_scripts_on(d, k)) {
        if (!subSc || subSc->css.empty()) continue;
        subLaid = doc_css_group_lay(d, k, *subSc, (int)subKids.size(), said, clock, px);
        break;
      }
      double minX = 1e18, maxX = -1e18, minY = 1e18, maxY = -1e18;
      for (size_t i = 0; i < subKids.size(); ++i) {
        float cw = 0.f, ch = 0.f;
        css_child_size_px(d, subKids[i], said, clock, px, &cw, &ch, depth + 1);
        double cx = doc_number(d, subKids[i], "x", said, 0) / px;
        double cy = doc_number(d, subKids[i], "y", said, 0) / px;
        if (i < subLaid.size()) {
          cx += subLaid[i].x / px;
          cy += subLaid[i].y / px;
          cw *= (float)std::fabs(subLaid[i].scale_x);
          ch *= (float)std::fabs(subLaid[i].scale_y);
        }
        minX = std::min(minX, cx - 0.5 * cw);
        maxX = std::max(maxX, cx + 0.5 * cw);
        minY = std::min(minY, cy - 0.5 * ch);
        maxY = std::max(maxY, cy + 0.5 * ch);
      }
      if (maxX > minX && maxY > minY) {
        *outW = (float)((maxX - minX) * sz * sx);
        *outH = (float)((maxY - minY) * sz * sy);
        return;
      }
    }
  }
  filament::math::float2 half{0.5f};
  doc_eval_half(d, k, &half);
  *outW = (float)(2.0 * half.x * sz * sx / px);
  *outH = (float)(2.0 * half.y * sz * sy / px);
}

// The copies a .css expression lays on a group (`shape == "null"`): its direct
// child layers arranged by Blitz + Stylo + Taffy (Flexbox, Grid, transforms,
// opacity) in real time.
std::vector<ScriptCopy> doc_css_group_lay(Doc& d, int group, DocScript& sc,
                                          int n, double said, double clock,
                                          double px) {
  std::vector<ScriptCopy> made((size_t)std::max(0, n));
  if (n <= 0 || px <= 0.0) return made;
  std::vector<int> kids;
  for (const int t : doc_laid(d))
    if (t != group && (int)host_literal(d, t, "parent", 0, 0) == group)
      kids.push_back(t);
  const size_t m = std::min(made.size(), kids.size());
  if (m == 0) return made;

  std::string penned, varKeyPart;
  doc_css_var_overrides(d, group, sc, said, &penned, &varKeyPart);
  const double high = doc_comp_high(d);
  const uint32_t pageW =
      (uint32_t)std::max(1.0, std::round(high * d.stage->w / d.stage->h));
  const uint32_t pageH = (uint32_t)std::max(1.0, std::round(high));
  const std::string key =
      std::to_string(pageW) + "x" + std::to_string(pageH) + "\n" + varKeyPart;

  DocScript::GroupPage& gp = sc.groupPages[group];
  if (!gp.page || gp.made_for != key) {
    gp.made_for = key;
    gp.page = std::shared_ptr<MotoliiCssGroup>(
        motolii_css_group_new(penned.c_str(), sc.html.c_str(), pageW, pageH),
        motolii_css_group_free);
  }
  if (!gp.page) return made;

  std::vector<float> sizes;
  sizes.reserve(m * 2);
  std::vector<std::string> nameStore;
  nameStore.reserve(m);
  std::vector<const char*> namePtrs;
  namePtrs.reserve(m);
  for (size_t i = 0; i < m; ++i) {
    const int k = kids[i];
    float cw = 0.f, ch = 0.f;
    css_child_size_px(d, k, said, clock, px, &cw, &ch);
    sizes.push_back(cw);
    sizes.push_back(ch);
    nameStore.push_back(doc_word(d, k, "name"));
  }
  for (const std::string& nm : nameStore) namePtrs.push_back(nm.c_str());

  std::vector<double> out(m * 19);
  if (motolii_css_group_at(gp.page.get(), clock, sizes.data(), namePtrs.data(),
                           (int32_t)m, out.data()) != (int32_t)m)
    return made;

  // Convert CSS pixels (y down) to stage units (y up). Translation goes into
  // ScriptCopy x/y/z so it is not distorted by the child's own scale; the
  // linear 3x3 goes into ScriptCopy.matrix with y-sign flip.
  const double s[4] = {1.0, -1.0, 1.0, 1.0};
  for (size_t i = 0; i < m; ++i) {
    const double* row = &out[i * 19];
    made[i].opacity = row[0];
    made[i].scale_x = row[1];
    made[i].scale_y = row[2];
    const double* mat = row + 3;
    made[i].x = mat[12] * px;
    made[i].y = -mat[13] * px;
    made[i].z = mat[14] * px;
    for (int col = 0; col < 4; ++col)
      for (int r = 0; r < 4; ++r)
        made[i].matrix[col * 4 + r] =
            col == 3 ? (r == 3 ? 1.0 : 0.0) : mat[col * 4 + r] * s[r] / s[col];
  }
  return made;
}

// The copies a .css expression lays: the letters (or words) of a split text,
// moved as the pen's page moves them at `clock` seconds (community/css/css.h).
// Its boxes are where the text lays its letters, in project pixels, one CSS
// pixel each (`px` stage units); its y runs down, the stage's up.
std::vector<ScriptCopy> doc_css_lay(Doc& d, int layer, DocScript& sc, int n,
                                    double clock, double px) {
  std::vector<ScriptCopy> made((size_t)std::max(0, n));
  const auto sh = d.on_stage.shown.find(layer);
  if (sh == d.on_stage.shown.end() || !sh->second.drawn) return made;
  const std::vector<filament::math::float2>& letters =
      sh->second.drawn->letters;
  const std::string words = doc_word(d, layer, "text");
  const bool by_words = doc_word(d, layer, "split") == "words";
  filament::math::float2 half{0.5f};
  doc_eval_half(d, layer, &half);
  // The size the letters are drawn at, in project pixels: the page's em.
  const float font = (float)(sh->second.drawn->em * 2.0 * half.y / px);
  DocScript::Page& p = sc.pages[layer];
  std::string penned, varKeyPart;
  doc_css_var_overrides(d, layer, sc, clock, &penned, &varKeyPart);
  const std::string key = words + (by_words ? "\n1\n" : "\n0\n") +
                          std::to_string(font) + "\n" + varKeyPart;
  if (!p.page || p.made_for != key) {
    const double high = doc_comp_high(d);
    p.made_for = key;
    p.page = std::shared_ptr<MotoliiCss>(
        motolii_css_new(penned.c_str(), sc.html.c_str(), words.c_str(), 0,
                        by_words, (uint32_t)(high * d.stage->w / d.stage->h),
                        (uint32_t)high, font),
        motolii_css_free);
  }
  const size_t m = std::min(made.size(), letters.size());
  std::vector<float> boxes;
  // Each letter's box as a pen lays it: across, from where it is set to its
  // advance; up and down, the font's line (the content area, which css.rs
  // sizes to the pen's line-height). Its middle is not the letter's middle.
  const filament::math::float2 line = sh->second.drawn->line;
  const std::vector<filament::math::float2>& across = sh->second.drawn->boxes;
  const auto box = [&](size_t i) {
    return i < across.size() ? across[i]
                             : filament::math::float2{
                                   letters[i].x, letters[i].y - letters[i].x};
  };
  for (size_t i = 0; i < m; ++i) {
    const filament::math::float2 b = box(i);
    boxes.insert(boxes.end(), {(float)((b.x * 2.f - 1.f) * half.x / px),
                               (float)((line.x * 2.f - 1.f) * half.y / px),
                               (float)(b.y * 2.f * half.x / px),
                               (float)((line.y - line.x) * 2.f * half.y / px)});
  }
  std::vector<double> out(m * 17);
  if (!p.page || motolii_css_at(p.page.get(), clock, boxes.data(), (int32_t)m,
                                out.data()) != (int32_t)m)
    return made;
  // Each matrix moves the letter about its box's middle. Made about the
  // letter's middle (doc_letter_middle) instead, the box's middle being `o`
  // from it: T(o) M T(-o), which adds o - M o to the translation.
  const double oy = (line.x + line.y - 1.0) * half.y / px;
  for (size_t i = 0; i < m; ++i) {
    const filament::math::float2 b = box(i);
    const double ox =
        (2.0 * b.x + b.y - letters[i].x - letters[i].y) * half.x / px;
    double* a = &out[i * 17 + 1];
    for (int row = 0; row < 3; ++row)
      a[12 + row] += (row == 0   ? ox
                      : row == 1 ? oy
                                 : 0.0) -
                     a[row] * ox - a[4 + row] * oy;
  }
  // From CSS pixels, y down, to stage units, y up: each entry (row, column)
  // times s[row] / s[column].
  const double s[4] = {px, -px, px, 1};
  for (size_t i = 0; i < m; ++i) {
    made[i].opacity = out[i * 17];
    for (int col = 0; col < 4; ++col)
      for (int row = 0; row < 4; ++row)
        made[i].matrix[col * 4 + row] =
            out[i * 17 + 1 + col * 4 + row] * s[row] / s[col];
  }
  return made;
}
}  // namespace

std::vector<ScriptCopy> doc_expressions_lay(
    Doc& d, int layer, const std::vector<DocOwnedScript>& scs, int n,
    double said, double clock, double gone) {
  std::vector<ScriptCopy> all;
  for (const DocOwnedScript& item : scs) {
    DocScript* sc = item.script;
    if (!sc) continue;
    const int owner = item.owner > 0 ? item.owner : layer;
    const EvalCtx ctx = doc_each_eval_ctx(d, owner, layer, said);
    std::map<std::string, double> numbers;
    std::map<std::string, std::string> words;
    for (size_t i = 0; i < sc->parameters.size(); ++i) {
      if (sc->parameters[i].kind == "select") {
        const std::string w =
            doc_sample(d, owner, sc->names[i].c_str(), ctx).word();
        words[sc->parameters[i].name] =
            w.empty() ? sc->parameters[i].words.substr(
                            0, sc->parameters[i].words.find(' '))
                      : w;
      } else
        numbers[sc->parameters[i].name] = doc_number(
            d, owner, sc->names[i].c_str(), ctx, sc->parameters[i].usual);
    }
    // A macro adds to the parameters it turns: Min + (Max - Min) * macro, minus
    // the macro's value at its default. See doc_macro_adds.
    for (size_t i = 0; i < sc->parameters.size(); ++i) {
      const double v = doc_number(d, owner, sc->names[i].c_str(), ctx,
                                  sc->parameters[i].usual);
      for (const ScriptParameter::Turned& t : sc->parameters[i].turns)
        numbers[t.name] += (t.high - t.low) * (v - sc->parameters[i].usual);
    }
    numbers["groupIndex"] = (double)ctx.index;
    numbers["groupCount"] = (double)std::max(1, ctx.count);
    // Expose layer metadata & stage timing so scripts and AE expressions see
    // real project FPS, BPM/beat, stacking index and layer identity.
    const std::string kind = doc_word(d, layer, "kind");
    words["kind"] = kind;
    words["name"] = doc_word(d, layer, "name");
    if (kind == "text") {
      words["text"] = doc_word(d, layer, "text");
      words["split"] = doc_word(d, layer, "split");
    }
    const double raw_fps = doc_number(d, 0, "frame_rate", 0, 60.0);
    const double fps = raw_fps > 0.0 ? raw_fps : 60.0;
    const double bpm = doc_number(d, 0, "bpm", said, 0.0);
    const double bpm_from = doc_number(d, 0, "bpm_from", 0, 0.0);
    const std::vector<int> laid = doc_laid(d);
    int stack_index = 0;
    for (size_t idx = 0; idx < laid.size(); ++idx)
      if (laid[idx] == layer) {
        stack_index = (int)idx + 1;
        break;
      }
    numbers["fps"] = fps;
    numbers["frame"] = said * fps;
    numbers["bpm"] = bpm;
    numbers["bpm_from"] = bpm_from;
    numbers["beat"] = bpm > 0.0 ? (said - bpm_from) * bpm / 60.0 : 0.0;
    numbers["start"] = host_literal(d, layer, "start", 0, 0);
    numbers["parent"] = doc_number(d, layer, "parent", 0, 0);
    numbers["index"] = (double)stack_index;
    numbers["numLayers"] = (double)laid.size();
    // How long the layer lasts. An Out ends it earlier, hence `gone`.
    const double dur =
        host_literal(d, layer, "duration", 0, core::kDefaultLayerDuration);
    numbers["duration"] =
        (dur > 0.0 ? std::max(core::kMinLayerDuration, dur)
                   : core::kDefaultLayerDuration) +
        gone;
    // How long the project runs, so that a flow goes round a whole number of
    // times in it.
    numbers["round"] = d.on_stage.round;
    // The layer's own number, as a relation's things have `id`: what an
    // expression hands layerValue to ask where its own copies are.
    numbers["id"] = layer;
    // The project's size in pixels, so an expression written in After Effects'
    // pixels knows where its composition's corner is.
    numbers["wide"] = doc_comp_wide(d);
    numbers["high"] = doc_comp_high(d);
    // The project's second, After Effects' `time`: what layerValue, sampleImage
    // and fromWorld are asked at. each()'s own t counts from where the layer
    // begins.
    numbers["time"] = said;
    if (sc->run) doc_script_reads(d, *sc->run);
    // The fourth argument is the size of one project pixel in stage units at
    // the layer's depth. The last argument is the copies laid by the earlier
    // scripts, the fifth argument of each(); see script_runner.h.
    const double px = doc_eval_stage_pixel(d, layer, said);
    // A page's pixel is a project pixel as the letters are seen. The letters
    // are laid at size 1 and the layer's size scales them afterwards, so
    // one such pixel is that many times smaller where they are laid.
    const std::vector<ScriptCopy> made =
        sc->run ? sc->run->copies(n, clock, numbers, words, px, all)
        : host_literal_word(d, layer, "shape") == "null"
            ? doc_css_group_lay(d, layer, *sc, n, said, clock, px)
            : doc_css_lay(
                  d, layer, *sc, n, clock,
                  px / std::max(1e-6, doc_number(d, layer, "size", said, 1)));
    if (all.empty())
      all = made;
    else
      for (size_t i = 0; i < all.size() && i < made.size(); ++i)
        doc_expression_over(all[i], made[i]);
  }
  return all;
}

std::string doc_expressions_said(Doc& d, int layer) {
  if (layer <= 0 || doc_group_is_each(d, layer)) return "";
  std::string all = host_literal_word(d, layer, "script");
  for (const std::string& file : host_fx_expanded(d, layer)) all += " " + file;
  for (const int group : doc_each_groups_for(d, layer)) {
    all += " @" + std::to_string(group) + ":" +
           host_literal_word(d, group, "script");
    for (const std::string& file : host_fx_expanded(d, group))
      all += " " + file;
  }
  return all;
}

}  // namespace motolii
