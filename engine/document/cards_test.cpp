// doc_cards_of: which cards the inspector shows for a layer, and the cards a
// layer can be given besides (`more`).
//
// The expected cards are read off engine/document/card_table.h by hand, not
// taken from the engine: a card shows while the property it names reads one of
// the words it lists, and a card marked "added" shows only once one of its
// values is set.
//
// A Doc cannot be made by doc_open here (it builds the stage in Filament, which
// needs a Metal device), so the layers are rows of an in-memory SQLite file
// with the same keyframe table doc_open makes.

#include "document/cards.h"

#include <gtest/gtest.h>
#include <sqlite3.h>

#include <chrono>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <string>

#include "community/after_effects/lottie_slots.h"
#include "community/isf/isf.h"
#include "community/quickjs/panel_script.h"
#include "shelf/shelf_folders.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/easings_put.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/presets.h"
#include "document/evaluate/bodies.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/match/match_look.h"
#include "stage/effects/fx_plugin.h"
#include "stage/effects/screen_fx.h"
#include "stage/render/gltf_model.h"
#include "stage/layer_effects/fx_kind.h"
#include "document/scripts/expressions.h"
#include "document/signals/signals_eval.h"

namespace motolii {
namespace {

class Layer {
 public:
  Layer(const char* kind)
      : d(new Doc) {  // (not freed, as the engine never frees one either)
    sqlite3_open(":memory:", &d->file);
    sqlite3_exec(
        d->file,
        "create table keyframe(layer integer, name text, at numeric, "
        "value, easing text, primary key(layer, name, at)) without rowid;"
        "create table easing(name text primary key, expression text) without "
        "rowid;"
        "create table undo_step(n integer primary key, change blob, undone "
        "integer default 0, made real);"
        "create table history_step(n integer primary key, made real, summary "
        "text, changes text);"
        "create table layer(id integer primary key autoincrement);"
        "create table setting(name text primary key, value text) without rowid;",
        nullptr, nullptr, nullptr);
    Say("kind", kind);
  }
  void Say(const char* name, const char* word, int id = 1) {
    sqlite3_exec(d->file,
                 sqlite3_mprintf("insert or replace into keyframe(layer, name, "
                                 "at, value) values(%d, %Q, 0.0, %Q)",
                                 id, name, word),
                 nullptr, nullptr, nullptr);
    doc_forget(*d);
  }
  void Put(const char* name, double is, int id = 1) {
    sqlite3_exec(d->file,
                 sqlite3_mprintf("insert or replace into keyframe(layer, name, "
                                 "at, value) values(%d, %Q, 0.0, %!.17g)",
                                 id, name, is),
                 nullptr, nullptr, nullptr);
    doc_forget(*d);
  }
  // The cards shown, and the cards that could be added.
  std::string Cards() {
    doc_forget(*d);
    more.clear();
    return doc_cards_of(*d, 1, &more);
  }
  std::string more;
  Doc* d;
};

bool Has(const std::string& cards, const char* title) {
  return cards.find(std::string(title) + ":") != std::string::npos;
}

// Surface is an "added" card: until a value of it is set it is only on offer
// (`more`).
TEST(Cards, ASolidIsOfferedTheLitSurfaceWithNoMaterialSaid) {
  Layer solid("solid");
  solid.Cards();
  EXPECT_TRUE(Has(solid.more, "Surface")) << solid.more;
  EXPECT_FALSE(Has(solid.more, "Glass")) << solid.more;
}

TEST(Cards, AMaterialSaidShowsItsOwnCardOnly) {
  for (const auto& [shading, card] : {std::pair{"glass", "Glass"},
                                      {"filament_glass", "Glass"},
                                      {"lacquer", "Lacquer"},
                                      {"bubble", "Bubble"},
                                      {"cloth", "Surface"},
                                      {"subsurface", "Surface"}}) {
    Layer solid("solid");
    solid.Say("shading", shading);
    const std::string cards = solid.Cards();
    EXPECT_TRUE(Has(cards, card)) << shading << ": " << cards;
    for (const char* other : {"Surface", "Glass", "Lacquer", "Bubble"})
      if (std::string(other) != card)
        EXPECT_FALSE(Has(cards, other)) << shading << " shows " << other;
  }
}

TEST(Cards, AFlatLayerIsOfferedNoSurfaceUntilItIsPlacedInDepth) {
  Layer image("image");
  image.Cards();
  EXPECT_FALSE(Has(image.more, "Surface")) << image.more;
  image.Say("space", "3d");
  image.Cards();
  EXPECT_TRUE(Has(image.more, "Surface")) << image.more;
}

// After Effects' Character and Paragraph panels are one place for text: the
// splitting, slant and wrapping are on the Text card, extra strokes live on
// their own Stroke cards (added as the user asks for them), and there is no
// card of their own for the Character/Paragraph split.
TEST(Cards, ATextLayerKeepsItsSplitSlantAndWrapOnTheTextCard) {
  Layer text("text");
  const std::string cards = text.Cards();
  const size_t at = cards.find("Text:");
  ASSERT_NE(at, std::string::npos) << cards;
  const std::string line = cards.substr(at, cards.find(';', at) - at);
  for (const char* name : {" split", " italic", " wrap", " wrap_at"})
    EXPECT_NE(line.find(name), std::string::npos) << line;
  EXPECT_FALSE(Has(cards, "Type")) << cards;
}

// Each extra stroke on a text has its own Stroke card, keyed by a per-instance
// id so the same layer can wear several.
TEST(Cards, ATextLayerGetsAStrokeCardPerInstanceInItsStrokesList) {
  Layer text("text");
  EXPECT_FALSE(Has(text.Cards(), "Stroke")) << text.Cards();
  text.Say("strokes", "a1b2c3: d4e5f6:");
  const std::string cards = text.Cards();
  const size_t first = cards.find("Stroke:");
  ASSERT_NE(first, std::string::npos) << cards;
  const std::string one = cards.substr(first, cards.find(';', first) - first);
  EXPECT_NE(one.find("a1b2c3:stroke"), std::string::npos) << one;
  EXPECT_NE(one.find("a1b2c3:stroke_width"), std::string::npos) << one;
  const size_t second = cards.find("Stroke:", first + 1);
  ASSERT_NE(second, std::string::npos) << cards;
  EXPECT_NE(cards.find("d4e5f6:stroke", second), std::string::npos) << cards;
}

TEST(Cards, TrimPathsShowsOnPathsCard) {
  Layer shape("shape");
  shape.Put("trim", 0.5);
  const std::string cards = shape.Cards();
  EXPECT_TRUE(Has(cards, "Paths")) << cards;
  EXPECT_NE(cards.find("trim trim_begin trim_offset"), std::string::npos)
      << cards;
}

// These cards are chosen by what the layer has set, not by a condition of their
// own: until then they are on offer.
TEST(Cards, AddedCardsAreOnOfferBeforeTheyAreSet) {
  Layer shape("shape");
  shape.Cards();
  EXPECT_TRUE(Has(shape.more, "Time Remap")) << shape.more;
  Layer video("video");
  video.Cards();
  EXPECT_TRUE(Has(video.more, "Datamosh")) << video.more;
  Layer solid("solid");
  solid.Cards();
  EXPECT_TRUE(Has(solid.more, "Points")) << solid.more;
}

TEST(Cards, ATimeRemapIsShownOnceSet) {
  Layer image("image");
  image.Say("file", "a.js");
  image.Put("time_remap", 2.0);
  const std::string cards = image.Cards();
  EXPECT_TRUE(Has(cards, "Time Remap"));
  EXPECT_NE(cards.find("frame_rate"), std::string::npos) << cards;

  Layer stepped("shape");
  stepped.Put("frame_rate", 12.0);
  const std::string steppedCards = stepped.Cards();
  EXPECT_TRUE(Has(steppedCards, "Time Remap")) << steppedCards;
  EXPECT_NE(steppedCards.find("frame_rate"), std::string::npos) << steppedCards;
}

TEST(Cards, AGradientShowsOnFillCardWhenSet) {
  Layer shape("shape");
  shape.Say("fill", "ff0000 0000ff");
  shape.Put("gradient_angle", 45.0);
  const std::string cards = shape.Cards();
  EXPECT_TRUE(Has(cards, "Fill")) << cards;
  EXPECT_NE(cards.find("gradient_angle"), std::string::npos) << cards;
}

TEST(Cards, VideoShowsAudioCardWithoutTimelineControls) {
  Layer video("video");
  const std::string cards = video.Cards();
  EXPECT_TRUE(Has(cards, "Audio")) << cards;
  EXPECT_FALSE(Has(cards, "Media")) << cards;
  EXPECT_FALSE(Has(cards, "Play")) << cards;
  const size_t at = cards.find("Audio:");
  ASSERT_NE(at, std::string::npos) << cards;
  const std::string line = cards.substr(at, cards.find(';', at) - at);
  for (const char* name : {" volume", " beats"})
    EXPECT_NE(line.find(name), std::string::npos) << line;
  for (const char* moved : {" begin", " speed", " speed_hold", " frame_rate"})
    EXPECT_EQ(line.find(moved), std::string::npos) << line;
}

TEST(Cards, SignalsPipeDrivesNumbersRelativelyAndStacksWithoutMacrosCard) {
  Layer shape("shape");
  EXPECT_FALSE(Has(shape.Cards(), "Macros"));
  EXPECT_FALSE(Has(shape.more, "Macros")) << shape.more;

  // Relative `+` pipe adds on top of keyframes (Base + Wave) without clobbering.
  ASSERT_TRUE(doc_key(*shape.d, 1, "rotate", 0.0, 10.0));
  ASSERT_TRUE(doc_key(*shape.d, 1, "rotate", 1.0, 50.0));
  shape.Say("signals",
            "rotate + -20 20 wave sine 1.0 0.0\n"
            "opacity = 1.0 0.0 wave square 2.0 0.0");
  // At t=0.0: base=10, sin(0)=0 -> wave=0.5 -> mapped=0 -> 10.
  EXPECT_NEAR(doc_number(*shape.d, 1, "rotate", 0.0, 0), 10.0, 1e-5);
  // At t=0.25: base=20, sin(pi/2)=1 -> wave=1.0 -> mapped=+20 -> 40.
  EXPECT_NEAR(doc_number(*shape.d, 1, "rotate", 0.25, 0), 40.0, 1e-5);
  // Inverted range on `=`: square is 1 at t=0.1 -> 0.0, 0 at t=0.35 -> 1.0.
  EXPECT_NEAR(doc_number(*shape.d, 1, "opacity", 0.1, 1), 0.0, 1e-5);
  EXPECT_NEAR(doc_number(*shape.d, 1, "opacity", 0.35, 1), 1.0, 1e-5);

  // Stacked pipes (`+` then `*`) and `!` mute flag.
  shape.Say("signals",
            "scale_x + 0 1 wave sine 1.0 0.0\n"
            "scale_x !+ 0 100 wave sine 1.0 0.0\n"
            "scale_x * 2 2 wave sine 1.0 0.0");
  shape.Put("scale_x", 1.0);
  // Base 1.0 + 1.0 (at t=0.25, muted +100 skipped) * 2.0 = 4.0.
  EXPECT_NEAR(doc_number(*shape.d, 1, "scale_x", 0.25, 1), 4.0, 1e-5);

  // Same-layer & cross-layer `ref` linking + cycle guard.
  shape.Say("kind", "shape", 2);
  shape.Put("rotate", 90.0, 1);
  shape.Say("signals", "", 1);
  shape.Say("signals", "scale_x = 1.0 3.0 ref 1 rotate 0 180", 2);
  EXPECT_NEAR(doc_number(*shape.d, 2, "scale_x", 0, 1), 2.0, 1e-5);
  shape.Say("signals", "rotate = 0 180 ref 2 scale_x 1 3", 1);
  EXPECT_TRUE(std::isfinite(doc_number(*shape.d, 2, "scale_x", 0, 1)));
}

TEST(Cards, SignalBaseAndOwnInversionAndLiveHoverPreview) {
  Layer shape("shape");
  ASSERT_TRUE(doc_key(*shape.d, 1, "rotate", 0.0, 10.0));
  ASSERT_TRUE(doc_key(*shape.d, 1, "rotate", 1.0, 50.0));
  // Stacked `+` then `*`: at t=0.25, base=20, wave=1.0 -> (base + 20) * 2 = 80.
  shape.Say("signals",
            "rotate + -20 20 wave sine 1.0 0.0\n"
            "rotate * 2 2 wave sine 1.0 0.0\n"
            "opacity = 0.2 0.8 wave sine 1.0 0.0");

  double base = 0.0;
  ASSERT_TRUE(doc_signal_base(*shape.d, 1, "rotate", 0.25, 0.0, &base));
  EXPECT_NEAR(base, 20.0, 1e-5);
  EXPECT_NEAR(doc_number(*shape.d, 1, "rotate", 0.25, 0.0), 80.0, 1e-5);

  // Dragging effective display value 90 -> exact inverted Base = (90 / 2) - 20 = 25.
  EXPECT_NEAR(doc_signal_own(*shape.d, 1, "rotate", 0.25, 90.0), 25.0, 1e-5);
  // Replace (`=`) has zero slope in Base; returns shown value safely without NaN/div0.
  EXPECT_NEAR(doc_signal_own(*shape.d, 1, "opacity", 0.25, 0.4), 0.4, 1e-5);

  // Unmodulated property reports false for doc_signal_base.
  EXPECT_FALSE(doc_signal_base(*shape.d, 1, "x", 0.25, 0.0, &base));

  // Live hover overlay (`d.held.said`) activates doc_has_signals without committing to SQLite.
  shape.Say("signals", "");
  EXPECT_FALSE(doc_has_signals(*shape.d, 1));
  shape.d->held.layer = 1;
  shape.d->held.said["signals"] = "rotate + 0 10 wave sine 1.0 0.0";
  EXPECT_TRUE(doc_has_signals(*shape.d, 1));
  shape.d->held.said.clear();
  shape.d->held.layer = 0;
  EXPECT_FALSE(doc_has_signals(*shape.d, 1));
}

TEST(Cards, DiscreteWordKeyframesAndMorphPipesUnifyWithEvalCtx) {
  Layer doc("text");
  doc.Say("text", "Motolii");
  ASSERT_TRUE(doc_key_word(*doc.d, 1, "blend", 0.0, "multiply", "crossfade"));
  ASSERT_TRUE(doc_key_word(*doc.d, 1, "blend", 1.0, "screen"));
  EXPECT_EQ(doc_keys(*doc.d, 1, "blend"), 2);

  // Endpoints stay single-eval (blending() == false).
  const DocSample s0 = doc_sample(*doc.d, 1, "blend", 0.0);
  EXPECT_TRUE(s0.is_word);
  EXPECT_EQ(s0.word(), "multiply");
  EXPECT_FALSE(s0.blending());

  // Mid-segment carries (a, b, u, how) for dual-eval Crossfade.
  const DocSample sMid = doc_sample(*doc.d, 1, "blend", 0.25);
  EXPECT_TRUE(sMid.is_word);
  EXPECT_EQ(sMid.a_word, "multiply");
  EXPECT_EQ(sMid.b_word, "screen");
  EXPECT_NEAR(sMid.u, 0.25, 1e-6);
  EXPECT_EQ(sMid.how, Transition::Crossfade);
  EXPECT_TRUE(sMid.blending());
  EXPECT_EQ(sMid.word(), "multiply");
  EXPECT_EQ(doc_word_at(*doc.d, 1, "blend", 0.75), "screen");

  // Discrete morph pipe `~` works with zero keyframes, driven by EvalCtx index & field.
  doc.Say("box_shape", "rect");
  doc.Say("signals",
          "box_shape ~ morph circle 0 1 index linear 0 1\n"
          "opacity = 0 1 field 0 0 100");
  EvalCtx ctxIdx;
  ctxIdx.index = 1;
  ctxIdx.count = 5;  // 1 / 4 = 0.25
  const DocSample m = doc_sample(*doc.d, 1, "box_shape", ctxIdx);
  EXPECT_TRUE(m.is_word);
  EXPECT_EQ(m.a_word, "rect");
  EXPECT_EQ(m.b_word, "circle");
  EXPECT_NEAR(m.u, 0.25, 1e-6);
  EXPECT_EQ(m.how, Transition::Morph);
  EXPECT_TRUE(m.blending());

  EvalCtx ctxField;
  ctxField.x = 60.0;
  ctxField.y = 80.0;  // dist = 100 -> falloff 0.0
  EXPECT_NEAR(doc_number(*doc.d, 1, "opacity", ctxField, 1.0), 0.0, 1e-6);
  ctxField.x = 30.0;
  ctxField.y = 40.0;  // dist = 50 -> falloff 0.5
  EXPECT_NEAR(doc_number(*doc.d, 1, "opacity", ctxField, 1.0), 0.5, 1e-6);

  // Full SQLite reload round-trip preserves discrete word keyframes & transitions.
  doc_forget(*doc.d);
  const DocSample afterReload = doc_sample(*doc.d, 1, "blend", 0.25);
  EXPECT_TRUE(afterReload.is_word);
  EXPECT_EQ(afterReload.a_word, "multiply");
  EXPECT_EQ(afterReload.b_word, "screen");
  EXPECT_NEAR(afterReload.u, 0.25, 1e-6);
  EXPECT_EQ(afterReload.how, Transition::Crossfade);

  // Hardening: nullptr word rejects numeric/enum/locked bypass, NaN/Inf and
  // fanout self-cycles terminate safely in O(1).
  EXPECT_FALSE(doc_key_word(*doc.d, 1, "opacity", 0.0, nullptr));
  EXPECT_FALSE(doc_key_word(*doc.d, 1, "blend", 0.0, nullptr));
  std::string fanout;
  for (int k = 0; k < 16; ++k) fanout += "rotate + 0 1 ref 1 rotate 0 1\n";
  fanout += "rotate + nan inf wave noise 1e20 0\n";
  doc.Say("signals", fanout.c_str());
  const double safe = doc_number(*doc.d, 1, "rotate", 1.0, 0.0);
  EXPECT_TRUE(std::isfinite(safe));
}

TEST(Cards, CameraFrameCenteredAndZTargetInterpolation) {
  Layer doc("camera");
  // Camera card exposes target and distance alongside lens controls.
  const std::string cards = doc.Cards();
  EXPECT_TRUE(Has(cards, "Camera")) << cards;
  EXPECT_NE(cards.find("target"), std::string::npos) << cards;
  EXPECT_NE(cards.find("distance"), std::string::npos) << cards;

  // Default camera: frame at origin, eye at +kStageBack along Z.
  const DocViewCamera def = doc_view_camera_of(*doc.d, 1, 0.0);
  EXPECT_NEAR(def.look.x, 0.0, 1e-6);
  EXPECT_NEAR(def.look.y, 0.0, 1e-6);
  EXPECT_NEAR(def.look.z, 0.0, 1e-6);
  EXPECT_NEAR(def.eye.x, 0.0, 1e-6);
  EXPECT_NEAR(def.eye.y, 0.0, 1e-6);
  EXPECT_NEAR(def.eye.z, kStageBack, 1e-6);

  // Boxcam frame pan + distance zoom + 90 deg Y look-in tilt around pinned frame.
  doc.Put("x", 1.5, 1);
  doc.Put("distance", 0.5, 1);
  doc.Put("rotate_y", 90.0, 1);
  const DocViewCamera orb = doc_view_camera_of(*doc.d, 1, 0.0);
  EXPECT_NEAR(orb.look.x, 1.5, 1e-6);
  EXPECT_NEAR(orb.eye.x, 1.5 + kStageBack * 0.5, 1e-5);
  EXPECT_NEAR(orb.eye.z, 0.0, 1e-5);

  // Two target layers at different world positions.
  doc.Say("kind", "shape", 2);
  doc.Put("x", -2.0, 2);
  doc.Put("y", 1.0, 2);
  doc.Say("kind", "shape", 3);
  doc.Put("x", 4.0, 3);
  doc.Put("y", -1.0, 3);

  // Lock camera onto layer 2 at t=0 and layer 3 at t=2, with zero offset.
  doc.Put("x", 0.0, 1);
  doc.Put("rotate_y", 0.0, 1);
  sqlite3_exec(doc.d->file,
               "insert or replace into keyframe(layer, name, at, value, easing) "
               "values(1, 'target', 0.0, 2, 'Linear'), "
               "(1, 'target', 2.0, 3, 'Linear')",
               nullptr, nullptr, nullptr);
  doc_forget(*doc.d);

  // Discrete doc_number reports held target ID (never interpolates to bogus ID).
  EXPECT_DOUBLE_EQ(doc_number(*doc.d, 1, "target", 0.0, 0.0), 2.0);
  EXPECT_DOUBLE_EQ(doc_number(*doc.d, 1, "target", 1.0, 0.0), 2.0);
  EXPECT_DOUBLE_EQ(doc_number(*doc.d, 1, "target", 2.0, 0.0), 3.0);

  // World look-at point smoothly interpolates between layer 2 and layer 3.
  const DocViewCamera at0 = doc_view_camera_of(*doc.d, 1, 0.0);
  const DocViewCamera at1 = doc_view_camera_of(*doc.d, 1, 1.0);
  const DocViewCamera at2 = doc_view_camera_of(*doc.d, 1, 2.0);
  EXPECT_NEAR(at0.look.x, -2.0, 1e-6);
  EXPECT_NEAR(at0.look.y, 1.0, 1e-6);
  EXPECT_NEAR(at1.look.x, 1.0, 1e-6);
  EXPECT_NEAR(at1.look.y, 0.0, 1e-6);
  EXPECT_NEAR(at2.look.x, 4.0, 1e-6);
  EXPECT_NEAR(at2.look.y, -1.0, 1e-6);
}

TEST(Cards, EnvironmentLayerExposesRoomCardAndAnimatedIntensityRotation) {
  Layer env("environment");
  const std::string cards = env.Cards();
  EXPECT_TRUE(Has(cards, "Room")) << cards;
  EXPECT_NE(cards.find("room"), std::string::npos) << cards;
  EXPECT_NE(cards.find("environment_rotate"), std::string::npos) << cards;
  EXPECT_NE(cards.find("background"), std::string::npos) << cards;

  // Timeline environment object allows keyframing intensity & HDR rotation.
  sqlite3_exec(env.d->file,
               "insert or replace into keyframe(layer, name, at, value, easing) "
               "values(1, 'environment', 0.0, 0.5, 'Linear'), "
               "(1, 'environment', 2.0, 2.5, 'Linear'), "
               "(1, 'environment_rotate', 0.0, 0.0, 'Linear'), "
               "(1, 'environment_rotate', 2.0, 180.0, 'Linear')",
               nullptr, nullptr, nullptr);
  doc_forget(*env.d);
  EXPECT_NEAR(doc_number(*env.d, 1, "environment", 1.0, 1.0), 1.5, 1e-5);
  EXPECT_NEAR(doc_number(*env.d, 1, "environment_rotate", 1.0, 0.0), 90.0, 1e-5);
}

TEST(Cards, VismPackMergesExpressionAndShaderIntoOneCardAndExpandsSteps) {
  const std::filesystem::path dir =
      std::filesystem::temp_directory_path() / "motolii_vism_pack_test";
  std::error_code ec;
  std::filesystem::remove_all(dir, ec);
  std::filesystem::create_directories(dir, ec);

  {
    std::ofstream(dir / "motion.js")
        << "// --track@amp:Amp,0,2,0.5,0.01\n"
           "function each(i, n, t, k) { return { x: i * k.amp }; }\n";
    std::ofstream(dir / "glow.fs")
        << "/*{\"ISFVSN\":\"2\",\"INPUTS\":["
           "{\"NAME\":\"inputImage\",\"TYPE\":\"image\"},"
           "{\"NAME\":\"amount\",\"TYPE\":\"float\",\"DEFAULT\":0.4,\"MIN\":0,\"MAX\":1}"
           "]}*/\n"
           "void main() { gl_FragColor = IMG_NORM_PIXEL(inputImage, isf_FragNormCoord); }\n";
    std::ofstream(dir / "KineticAura.ui.js")
        << "function renderCard(ctx) { return ui.text('pack'); }\n";
    std::ofstream(dir / "vism.json")
        << "{\"name\":\"Kinetic Aura\",\"ui\":\"KineticAura.ui.js\","
           "\"steps\":[\"motion.js\",\"glow.fs\"]}\n";
  }

  const std::string packPath = (dir / "vism.json").generic_string();
  Layer shape("shape");
  shape.Say("shape", "rect");
  shape.Say("fx", ("a1b2c3:" + packPath).c_str());

  const std::string cards = shape.Cards();
  EXPECT_TRUE(Has(cards, "Kinetic Aura")) << cards;
  EXPECT_FALSE(Has(cards, "Motion")) << cards;
  EXPECT_FALSE(Has(cards, "glow")) << cards;
  const size_t at = cards.find("Kinetic Aura:");
  ASSERT_NE(at, std::string::npos);
  const std::string line = cards.substr(at, cards.find(';', at) - at);
  EXPECT_NE(line.find("js_amp"), std::string::npos) << line;
  EXPECT_NE(line.find("a1b2c3:js_glow_amount"), std::string::npos) << line;

  const auto steps = doc_fx_steps_with_ids(*shape.d, 1);
  ASSERT_EQ(steps.size(), 1u);
  EXPECT_EQ(steps[0], "a1b2c3:" + (dir / "glow.fs").generic_string());
  const auto exprs = doc_expressions_fx(*shape.d, 1);
  EXPECT_EQ(exprs.size(), 1u);
  EXPECT_EQ(panel_card_ui_file(packPath),
            (dir / "KineticAura.ui.js").generic_string());

  std::filesystem::remove_all(dir, ec);
}

TEST(Cards, VismBundleFolderResolvesMainAndUiWithoutManifest) {
  const std::filesystem::path dir =
      std::filesystem::temp_directory_path() / "motolii_vism_bundle_test" /
      "RadialField.vism";
  std::error_code ec;
  std::filesystem::remove_all(dir.parent_path(), ec);
  std::filesystem::create_directories(dir, ec);

  {
    std::ofstream(dir / "main.js")
        << "// Radial Field: scales copies inside a radius\n"
           "// --track@radius:Size,0,4,0.65,0.01\n"
           "function each(i, n, t, k) { return { size: 1 + k.radius }; }\n";
    std::ofstream(dir / "ui.js")
        << "function renderCard(ctx) { return ui.text('bundle'); }\n";
    std::ofstream(dir / "README.md") << "# Radial Field\n";
  }

  const std::string bundlePath = dir.generic_string();
  EXPECT_TRUE(vism_pack_is(bundlePath));
  const auto pack = doc_vism_pack(bundlePath);
  ASSERT_NE(pack, nullptr);
  EXPECT_EQ(pack->name, "RadialField");
  EXPECT_EQ(pack->about, "scales copies inside a radius");
  EXPECT_EQ(pack->ui, (dir / "ui.js").generic_string());
  ASSERT_EQ(pack->steps.size(), 1u);
  EXPECT_EQ(pack->steps[0], (dir / "main.js").generic_string());
  EXPECT_EQ(panel_card_ui_file(bundlePath), (dir / "ui.js").generic_string());

  Layer shape("shape");
  shape.Say("shape", "rect");
  shape.Say("fx", ("d4e5f6:" + bundlePath).c_str());
  const std::string cards = shape.Cards();
  EXPECT_TRUE(Has(cards, "RadialField")) << cards;
  EXPECT_NE(cards.find("js_radius"), std::string::npos) << cards;
  EXPECT_EQ(doc_expressions_fx(*shape.d, 1).size(), 1u);

  std::filesystem::remove_all(dir.parent_path(), ec);
}

TEST(Cards, GroupLayerExpressionDrivesDirectChildrenAsArrayAndOpacity) {
  const std::filesystem::path dir =
      std::filesystem::temp_directory_path() / "motolii_group_array_test";
  std::error_code ec;
  std::filesystem::remove_all(dir, ec);
  std::filesystem::create_directories(dir, ec);

  const std::filesystem::path exprFile = dir / "array_spread.js";
  {
    std::ofstream(exprFile)
        << "// --track@gap:Gap,0,2,0.5,0.01\n"
           "function each(i, n, t, k) {\n"
           "  return { x: i * k.gap, opacity: 1.0 - i * 0.25 };\n"
           "}\n";
  }

  Layer grp("shape");
  grp.Say("shape", "null", 1);
  grp.Put("order", 1.0, 1);
  grp.Say("fx", ("b1c2d3:" + exprFile.generic_string()).c_str(), 1);

  for (int id = 2; id <= 4; ++id) {
    grp.Say("kind", "shape", id);
    grp.Say("shape", "rect", id);
    grp.Put("parent", 1.0, id);
    grp.Put("order", (double)id, id);
  }

  for (int i = 0; i < 3; ++i) {
    const int child = 2 + i;
    ScriptCopy c;
    ASSERT_TRUE(doc_group_array_copy(*grp.d, child, 0.0, &c));
    EXPECT_NEAR(c.x, i * 0.5, 1e-5);
    EXPECT_NEAR(c.opacity, 1.0 - i * 0.25, 1e-5);
    const auto m = doc_place(*grp.d, child, 0.0);
    EXPECT_NEAR(m[3].x, i * 0.5, 1e-5);
    EXPECT_NEAR(doc_group_opacity(*grp.d, child, 0.0), 1.0 - i * 0.25, 1e-5);
  }
  // Group hull itself must not double-apply child[0]'s offset.
  const auto grpM = doc_place(*grp.d, 1, 0.0);
  EXPECT_NEAR(grpM[3].x, 0.0, 1e-5);

  std::filesystem::remove_all(dir, ec);
}

TEST(Cards, StageAndEnvironmentSupportGradientImageAndHdrFile) {
  Layer st("shape");
  Stage dummy{1280, 720};
  st.d->stage = &dummy;
  // Hold an open step so doc_change skips Filament's doc_match (no GPU in unit test).
  st.d->act.depth = 1;
  st.d->act.together = true;
  sqlite3_exec(st.d->file,
               "create table layer(id integer primary key);"
               "insert into layer(id) values(1);",
               nullptr, nullptr, nullptr);
  EXPECT_STREQ(doc_kind_of("/tmp/studio.hdr"), "environment");

  // Stage settings (layer 0) accepts multi-stop gradient, image, and HDR modes.
  EXPECT_TRUE(doc_say(*st.d, 0, "background", "0b1018 1e3a5f"));
  EXPECT_TRUE(doc_say(*st.d, 0, "background_gradient", "radial"));
  EXPECT_TRUE(doc_set(*st.d, 0, "background_angle", 45.0));
  EXPECT_TRUE(doc_say(*st.d, 0, "background_media", "/tmp/bg.png"));
  EXPECT_TRUE(doc_say(*st.d, 0, "hdr_file", "/tmp/studio.hdr"));
  EXPECT_TRUE(doc_say(*st.d, 0, "behind", "hdr"));
  EXPECT_FALSE(doc_say(*st.d, 0, "behind", "room"));
  EXPECT_TRUE(doc_say(*st.d, 0, "behind", "image"));
  EXPECT_FALSE(doc_say(*st.d, 0, "background", "not-a-hex"));

  std::string more;
  const std::string stageCards = doc_cards_of(*st.d, 0, &more);
  EXPECT_NE(stageCards.find("hdr_file"), std::string::npos) << stageCards;
  EXPECT_NE(stageCards.find("background_media"), std::string::npos)
      << stageCards;
  EXPECT_NE(stageCards.find("background_gradient"), std::string::npos)
      << stageCards;

  // Adding a .hdr file creates a timeline environment layer with hdr_file set.
  const int envId = doc_add(*st.d, "", "/tmp/studio.hdr");
  ASSERT_GT(envId, 0) << st.d->error;
  EXPECT_EQ(doc_word(*st.d, envId, "kind"), "environment");
  EXPECT_EQ(doc_word(*st.d, envId, "hdr_file"), "/tmp/studio.hdr");
  EXPECT_EQ(doc_word(*st.d, envId, "behind"), "hdr");
  st.d->stage = nullptr;
}

TEST(Cards, Space2DPinsZWhileAllowing3DRotationOverlay) {
  Layer doc("shape");
  doc.Say("shape", "null", 1);
  doc.Put("z", -3.0, 1);
  doc.Say("kind", "shape", 2);
  doc.Say("shape", "rect", 2);
  doc.Say("space", "2d", 2);
  doc.Put("parent", 1.0, 2);
  doc.Put("x", 1.25, 2);
  doc.Put("y", -0.5, 2);
  doc.Put("z", 5.0, 2);
  doc.Put("rotate_y", 45.0, 2);

  const auto m = doc_place(*doc.d, 2, 0.0);
  EXPECT_NEAR(m[3].x, 1.25, 1e-5);
  EXPECT_NEAR(m[3].y, -0.5, 1e-5);
  EXPECT_NEAR(m[3].z, 0.0, 1e-5);
  // 3D rotation stays alive for spinning overlay frames/badges.
  EXPECT_GT(std::fabs(m[0].z), 0.5);
}

TEST(Cards, CameraRigScaleKeeps2DScreenLockedAcrossFovAndOrtho) {
  Layer doc("camera");
  // Default 45 mm lens -> rigScale == 1.0.
  const auto defCam = doc_view_camera_of(*doc.d, 1, 0.0);
  EXPECT_NEAR(doc_camera_rig_scale(*doc.d, 1, defCam, false), 1.0, 1e-6);

  // Wide 22.5 mm lens doubles tan(fov/2) -> rigScale == 2.0 so 2D stays fixed.
  doc.Put("focal_length", 22.5, 1);
  const auto wideCam = doc_view_camera_of(*doc.d, 1, 0.0);
  EXPECT_NEAR(doc_camera_rig_scale(*doc.d, 1, wideCam, false), 2.0, 1e-6);

  // Telephoto 90 mm lens halves tan(fov/2) -> rigScale == 0.5.
  doc.Put("focal_length", 90.0, 1);
  const auto teleCam = doc_view_camera_of(*doc.d, 1, 0.0);
  EXPECT_NEAR(doc_camera_rig_scale(*doc.d, 1, teleCam, false), 0.5, 1e-6);

  // Orthographic camera scales by distance too.
  doc.Say("projection", "orthographic", 1);
  doc.Put("focal_length", 45.0, 1);
  doc.Put("distance", 2.0, 1);
  const auto orthoCam = doc_view_camera_of(*doc.d, 1, 0.0);
  EXPECT_NEAR(doc_camera_rig_scale(*doc.d, 1, orthoCam, false), 2.0, 1e-6);
}

TEST(Cards, FiltersCardsAndPropertiesFromEngineUsedReads) {
  // When the engine has built & evaluated a layer, doc_cards_of derives card
  // and property visibility directly from DocShownLayer::used — no manual
  // subtype hide tables needed.

  // 1. Null / group layer: engine reads only Transform & Blending; Fill, Paths,
  //    Line, Bevel, Side all disappear from active cards AND More.
  Layer grp("shape");
  grp.Say("shape", "null");
  {
    auto& shown = grp.d->on_stage.shown[1];
    shown.eval_used = true;
    shown.used = {"space", "parent", "x", "y", "z", "rotate", "opacity",
                  "blend", "clip"};
  }
  const std::string grpCards = grp.Cards();
  EXPECT_TRUE(Has(grpCards, "Transform")) << grpCards;
  EXPECT_TRUE(Has(grpCards, "Element")) << grpCards;
  EXPECT_FALSE(Has(grpCards, "Fill")) << grpCards;
  EXPECT_FALSE(Has(grpCards, "Paths")) << grpCards;
  EXPECT_FALSE(Has(grp.more, "Fill")) << grp.more;
  EXPECT_FALSE(Has(grp.more, "Paths")) << grp.more;
  EXPECT_FALSE(Has(grp.more, "Line")) << grp.more;
  EXPECT_FALSE(Has(grp.more, "Bevel")) << grp.more;

  // 2. 2D JS sketch (image): engine never reads round / stroke / marker, so
  //    Paths, Fill, and Playback disappear automatically.
  Layer sketch("image");
  sketch.Say("file", "/tmp/hud.js");
  {
    auto& shown = sketch.d->on_stage.shown[1];
    shown.eval_used = true;
    shown.used = {"space", "x", "y", "opacity", "blend"};
  }
  const std::string skCards = sketch.Cards();
  EXPECT_FALSE(Has(skCards, "Paths")) << skCards;
  EXPECT_FALSE(Has(sketch.more, "Paths")) << sketch.more;
  EXPECT_FALSE(Has(sketch.more, "Fill")) << sketch.more;
  EXPECT_FALSE(Has(sketch.more, "Playback")) << sketch.more;

  // 3. Raster photo (image): engine reads only `round` on Paths and `stroke`
  //    on Fill; both stay tucked under More until set, and Paths exposes only
  //    `round` (not bloat/zigzag/trim).
  Layer pic("image");
  pic.Say("file", "/tmp/photo.png");
  {
    auto& shown = pic.d->on_stage.shown[1];
    shown.eval_used = true;
    shown.used = {"space", "x", "y", "opacity", "blend", "round", "stroke",
                  "stroke_width"};
  }
  EXPECT_FALSE(Has(pic.Cards(), "Paths"));
  EXPECT_TRUE(Has(pic.more, "Paths")) << pic.more;
  EXPECT_NE(pic.more.find("Paths: round"), std::string::npos) << pic.more;
  EXPECT_EQ(pic.more.find("zigzag"), std::string::npos) << pic.more;

  // 4. Circle shape: engine reads round/trim/etc. but NOT points, inner,
  //    path_falloff, or heads — those hide automatically, while an explicitly
  //    saved value still surfaces.
  Layer circle("shape");
  circle.Say("shape", "circle");
  {
    auto& shown = circle.d->on_stage.shown[1];
    shown.eval_used = true;
    shown.used = {"space", "x", "y", "opacity", "fill", "round", "trim"};
  }
  const std::string cCards = circle.Cards();
  EXPECT_TRUE(Has(cCards, "Paths")) << cCards;
  EXPECT_EQ(cCards.find(" points"), std::string::npos) << cCards;
  EXPECT_EQ(cCards.find(" inner"), std::string::npos) << cCards;
  EXPECT_EQ(cCards.find(" path_falloff"), std::string::npos) << cCards;
  EXPECT_FALSE(Has(circle.more, "Line")) << circle.more;

  // 5. Light subtype (sun): engine reads sun_size / sun_halo, not falloff/cone.
  Layer sun("light");
  sun.Say("file", "sun");
  {
    auto& shown = sun.d->on_stage.shown[1];
    shown.eval_used = true;
    shown.used = {"x",         "y",        "z",           "fill",
                  "intensity", "shadows",  "sun_size",    "sun_halo",
                  "light_group"};
  }
  const std::string sunCards = sun.Cards();
  EXPECT_NE(sunCards.find("sun_size"), std::string::npos) << sunCards;
  EXPECT_EQ(sunCards.find("falloff"), std::string::npos) << sunCards;
  EXPECT_EQ(sunCards.find("cone"), std::string::npos) << sunCards;

  // 6. doc_note_used records reads inside DocBuildTrackScope even while paused.
  DocUsedSet recorded;
  {
    DocBuildTrackScope scope(circle.d->build_track, 1, nullptr, &recorded);
    DocBuildTrackPause pause(circle.d->build_track);
    (void)doc_number(*circle.d, 1, "round", 0.0, 0.0);
    (void)doc_word(*circle.d, 1, "fill");
  }
  EXPECT_TRUE(recorded.count("round") == 1);
  EXPECT_TRUE(recorded.count("fill") == 1);
}

TEST(Cards, PixelEffectsExposeCompositeFoldAndDefaultOpacityIsOne) {
  Layer shape("shape");
  shape.Say("shape", "circle");
  shape.Say("fx", "a1b2c3:shelves/effects/stylize/sl_ascii_boxes.wgsl");
  const std::string cards = shape.Cards();
  const size_t at = cards.find("ASCII Boxes:");
  ASSERT_NE(at, std::string::npos) << cards;
  const std::string line = cards.substr(at, cards.find(';', at) - at);
  for (const char* prop : {
           "a1b2c3:effect_mask",
           "a1b2c3:effect_mask_invert",
           "a1b2c3:effect_output",
           "a1b2c3:effect_output_invert",
           "a1b2c3:effect_background",
           "a1b2c3:effect_background_opacity",
           "a1b2c3:effect_blend",
           "a1b2c3:effect_opacity",
           "effect_space",
       })
    EXPECT_NE(line.find(prop), std::string::npos) << line;
  // Mask layer picker stays hidden until Mask is switched to "layer".
  EXPECT_EQ(line.find("a1b2c3:effect_mask_layer"), std::string::npos) << line;
  EXPECT_DOUBLE_EQ(doc_usual(*shape.d, "a1b2c3:effect_opacity"), 1.0);

  shape.Say("a1b2c3:effect_mask", "layer");
  const std::string cardsLayer = shape.Cards();
  const size_t at2 = cardsLayer.find("ASCII Boxes:");
  ASSERT_NE(at2, std::string::npos) << cardsLayer;
  const std::string line2 =
      cardsLayer.substr(at2, cardsLayer.find(';', at2) - at2);
  EXPECT_NE(line2.find("a1b2c3:effect_mask_layer"), std::string::npos) << line2;
}

TEST(Cards, FxKindUnifiedContractCoversEveryRuntimeAndPrefix) {
  EXPECT_EQ(fx_kind(""), FxKind::None);
  EXPECT_EQ(fx_kind("none"), FxKind::None);
  EXPECT_EQ(fx_kind("a1b2c3:blur.wgsl"), FxKind::Wgsl);
  EXPECT_EQ(fx_kind("glow.fs"), FxKind::Isf);
  EXPECT_EQ(fx_kind("a1b2c3:toy.glsl"), FxKind::Isf);
  EXPECT_EQ(fx_kind("toy.frag"), FxKind::Isf);
  EXPECT_EQ(fx_kind("toy.fsh"), FxKind::Isf);
  EXPECT_EQ(fx_kind("shader.tgpu.js"), FxKind::TypeGpu);
  EXPECT_EQ(fx_kind("a1b2c3:fluids.tsl.js"), FxKind::Worker);
  EXPECT_EQ(fx_kind("sim.webgpu.js"), FxKind::Worker);
  EXPECT_EQ(fx_kind("sim.ts"), FxKind::Worker);
  EXPECT_EQ(fx_kind("filter.py"), FxKind::Worker);
  EXPECT_EQ(fx_kind("fx.anm2"), FxKind::AviUtl);
  EXPECT_EQ(fx_kind("seg.vision"), FxKind::Vision);
  EXPECT_EQ(fx_kind("Glow.plugin"), FxKind::AePlugin);
  EXPECT_EQ(fx_kind("splat.mjs"), FxKind::Splat);
  EXPECT_EQ(fx_kind("move.am"), FxKind::AbsentMotion);
  EXPECT_EQ(fx_kind("anim.json"), FxKind::Json);
  EXPECT_EQ(fx_kind("pbr.mat"), FxKind::Material);
  EXPECT_EQ(fx_kind("sketch.js"), FxKind::Script);

  // Every GPU shader & external step is classified consistently as a screen
  // entry, while external steps route identically on layers and Layer 0 stage.
  for (FxKind k : {FxKind::Wgsl, FxKind::Isf, FxKind::TypeGpu}) {
    EXPECT_TRUE(fx_is_gpu_shader(k));
    EXPECT_FALSE(fx_is_external_step(k));
    EXPECT_TRUE(fx_is_screen_entry(k));
  }
  for (FxKind k :
       {FxKind::Worker, FxKind::AviUtl, FxKind::Vision, FxKind::AePlugin}) {
    EXPECT_FALSE(fx_is_gpu_shader(k));
    EXPECT_TRUE(fx_is_external_step(k));
    EXPECT_TRUE(fx_is_screen_entry(k));
  }
  EXPECT_FALSE(fx_is_screen_entry(FxKind::Script));
}

TEST(Cards, BrokenIsfShaderReportsUnifiedTroubleMessage) {
  const std::filesystem::path dir =
      std::filesystem::temp_directory_path() / "motolii_vst_live_param_test";
  std::error_code ec;
  std::filesystem::remove_all(dir, ec);
  std::filesystem::create_directories(dir, ec);

  // Broken ISF shader surfaces real error via unified fx_trouble_message.
  const std::filesystem::path broken = dir / "broken.fs";
  {
    std::ofstream(broken) << "void main() { gl_FragColor = totally_invalid_symbol; }\n";
  }
  EXPECT_EQ(isf_file(broken.generic_string()), "");
  EXPECT_FALSE(fx_trouble_message(broken.generic_string()).empty());

  std::filesystem::remove_all(dir, ec);
}

TEST(Cards, VstRackAggregatesPluginCapabilitiesUniformly) {
  struct StubPlugin final : public FxPlugin {
    std::string k, id;
    FxCaps c;
    StubPlugin(std::string k_, std::string id_, FxCaps c_)
        : k(std::move(k_)), id(std::move(id_)), c(c_) {}
    std::string key() const override { return k; }
    std::string instanceId() const override { return id; }
    FxCaps caps() const override { return c; }
    void process(const FxProcessContext&) override {}
  };

  ScreenStack st;
  EXPECT_FALSE(st.hasExternalSteps());
  EXPECT_FALSE(st.needsDepth());
  EXPECT_FALSE(st.needsMesh());
  EXPECT_TRUE(st.allExternalCacheable());

  FxCaps gpuCaps;
  gpuCaps.gpuShader = true;
  gpuCaps.cacheable = true;
  st.rack.push_back(std::make_shared<StubPlugin>("glow.fs", "", gpuCaps));
  EXPECT_FALSE(st.hasExternalSteps());
  EXPECT_FALSE(st.needsDepth());
  EXPECT_FALSE(st.needsMesh());
  EXPECT_TRUE(st.allExternalCacheable());

  FxCaps workerCaps;
  workerCaps.needsDepth = true;
  workerCaps.needsMesh = true;
  workerCaps.opaqueGenerator = true;
  workerCaps.cacheable = true;
  st.rack.push_back(
      std::make_shared<StubPlugin>("a1:fluid.tsl.js", "a1", workerCaps));
  EXPECT_TRUE(st.hasExternalSteps());
  EXPECT_TRUE(st.needsDepth());
  EXPECT_TRUE(st.needsMesh());
  EXPECT_TRUE(st.allExternalCacheable());

  FxCaps visionCaps;
  visionCaps.cacheable = false;
  st.rack.push_back(
      std::make_shared<StubPlugin>("b2:mask.vision", "b2", visionCaps));
  EXPECT_TRUE(st.hasExternalSteps());
  EXPECT_FALSE(st.allExternalCacheable());
}

TEST(Cards, WordAtResolvesOklabScrambleAndShapeMorph) {
  Layer doc("text");
  // 1. OKLab color morph on fill (6-digit and 8-digit hex) + Step stays snapped.
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "fill", 0.0, "ff0000", "linear"));
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "fill", 1.0, "00ffff", "linear"));
  const std::string mid_color = doc_word_at(*doc.d, 1, "fill", 0.5);
  EXPECT_EQ(mid_color.size(), 6u);
  EXPECT_NE(mid_color, "ff0000");
  EXPECT_NE(mid_color, "00ffff");

  EXPECT_TRUE(doc_key_word(*doc.d, 1, "text_bg", 0.0, "ff000040", "step"));
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "text_bg", 1.0, "0000ffcc", "step"));
  EXPECT_EQ(doc_word_at(*doc.d, 1, "text_bg", 0.4), "ff000040");
  EXPECT_EQ(doc_word_at(*doc.d, 1, "text_bg", 0.9), "ff000040");
  EXPECT_EQ(doc_word_at(*doc.d, 1, "text_bg", 1.0), "0000ffcc");

  // 2. UTF-8 Scramble word morph preserves valid multi-byte Japanese codepoints.
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "text", 0.0, "PHOTOSHOP", "scramble"));
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "text", 1.0, "MOTOLII動画", "scramble"));
  const std::string mid_text = doc_word_at(*doc.d, 1, "text", 0.5);
  EXPECT_NE(mid_text, "PHOTOSHOP");
  EXPECT_NE(mid_text, "MOTOLII動画");
  EXPECT_NE(mid_text.find("MOTO"), std::string::npos) << mid_text;
  EXPECT_EQ(doc_word_at(*doc.d, 1, "text", 1.0), "MOTOLII動画");

  // 3. box_shape emits morph|<a>|<b>|<u> while blending.
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "box_shape", 0.0, "rect", "morph"));
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "box_shape", 1.0, "diamond", "morph"));
  EXPECT_EQ(doc_word_at(*doc.d, 1, "box_shape", 0.5),
            "morph|rect|diamond|0.5000");

  // 4. Solid-to-multi-stop gradient OKLab ramp morph produces N interpolated stops.
  Layer rampDoc("shape");
  EXPECT_TRUE(doc_key_word(*rampDoc.d, 1, "fill", 0.0, "101020", "linear"));
  EXPECT_TRUE(
      doc_key_word(*rampDoc.d, 1, "fill", 1.0, "ff2e63 08f7fe", "linear"));
  const std::string mid_ramp = doc_word_at(*rampDoc.d, 1, "fill", 0.5);
  EXPECT_NE(mid_ramp.find(' '), std::string::npos) << mid_ramp;
  EXPECT_EQ(mid_ramp.size(), 13u) << mid_ramp;  // "rrggbb rrggbb"
}

TEST(Cards, EvalCtxBlendContinuumAndDualFxTopology) {
  Layer doc("shape");
  // 1. Copy context automatically feeds `EvalCtx(index, count, x, y)` into
  //    doc_number/doc_word_at for wave phase-per-index and linear_x field.
  doc.Say("signals",
          "y + 0 1 wave tri 1 0 0.25\n"
          "opacity = 0 1 field linear_x -1 1\n"
          "fill ~ linear 00ffff 0 1 index");
  doc.Say("fill", "ff0000");
  doc.d->copy_context.copy = 2;
  doc.d->copy_context.n = 5;
  doc.d->copy_context.has_at = true;
  doc.d->copy_context.at = {0.5, 0.0, 0.0};
  EXPECT_NEAR(doc_number(*doc.d, 1, "y", 0.0, 0.0), 1.0, 1e-6);  // tri(0.5)=1
  EXPECT_NEAR(doc_number(*doc.d, 1, "opacity", 0.0, 1.0), 0.75, 1e-6);
  const std::string copy_fill = doc_word_at(*doc.d, 1, "fill", 0.0);
  EXPECT_EQ(copy_fill.size(), 6u);
  EXPECT_NE(copy_fill, "ff0000");
  EXPECT_NE(copy_fill, "00ffff");
  doc.d->copy_context = {};

  // 2. Blend mode continuum packs kA | (kB << 5) | (uQ << 10) | (mode << 18).
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "blend", 0.0, "multiply", "linear"));
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "blend", 1.0, "difference", "linear"));
  const int packed = (int)std::lround(doc_blend_way_sample(*doc.d, 1, 0.5));
  EXPECT_EQ(packed & 31, doc_blend_way_all("multiply"));
  EXPECT_EQ((packed >> 5) & 31, doc_blend_way_all("difference"));
  EXPECT_NEAR(((packed >> 10) & 255) / 255.0, 0.5, 0.02);
  EXPECT_EQ((packed >> 18) & 3, 0);

  // 3. Explicit crossfade vs default structural cascade & sandwich homotopy.
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "fx", 0.0, "a.fs b.fs", "crossfade"));
  EXPECT_TRUE(doc_key_word(*doc.d, 1, "fx", 1.0, "b.fs a.fs", "crossfade"));
  const DocFxDual dual = doc_fx_dual_steps(*doc.d, 1, 0.25);
  EXPECT_TRUE(dual.active);
  EXPECT_FALSE(dual.cascade);
  EXPECT_NEAR(dual.u, 0.25, 1e-6);
  ASSERT_EQ(dual.a.size(), 2u);
  ASSERT_EQ(dual.b.size(), 2u);
  EXPECT_EQ(dual.a[0], "a.fs");
  EXPECT_EQ(dual.b[0], "b.fs");

  Layer cascadeDoc("shape");
  // Default morph on swapped 2-op order emits sandwich homotopy: A(1-u) | B(1) | A(u).
  EXPECT_TRUE(doc_key_word(*cascadeDoc.d, 1, "fx", 0.0, "a.fs b.fs", "morph"));
  EXPECT_TRUE(doc_key_word(*cascadeDoc.d, 1, "fx", 1.0, "b.fs a.fs", "morph"));
  const DocFxDual sand = doc_fx_dual_steps(*cascadeDoc.d, 1, 0.3);
  EXPECT_TRUE(sand.active);
  EXPECT_TRUE(sand.cascade);
  ASSERT_EQ(sand.steps.size(), 3u);
  ASSERT_EQ(sand.weights.size(), 3u);
  EXPECT_EQ(sand.steps[0], "a.fs");
  EXPECT_EQ(sand.steps[1], "b.fs");
  EXPECT_EQ(sand.steps[2], "a.fs");
  EXPECT_NEAR(sand.weights[0], 0.7f, 1e-5f);
  EXPECT_NEAR(sand.weights[1], 1.0f, 1e-5f);
  EXPECT_NEAR(sand.weights[2], 0.3f, 1e-5f);

  // Heterogeneous morph emits serial pipe: midA(1-u) | midB(u).
  Layer serialDoc("shape");
  EXPECT_TRUE(doc_key_word(*serialDoc.d, 1, "fx", 0.0, "a.fs", "morph"));
  EXPECT_TRUE(doc_key_word(*serialDoc.d, 1, "fx", 1.0, "b.fs", "morph"));
  const DocFxDual ser = doc_fx_dual_steps(*serialDoc.d, 1, 0.4);
  EXPECT_TRUE(ser.active);
  EXPECT_TRUE(ser.cascade);
  ASSERT_EQ(ser.steps.size(), 2u);
  EXPECT_EQ(ser.steps[0], "a.fs");
  EXPECT_EQ(ser.steps[1], "b.fs");
  EXPECT_NEAR(ser.weights[0], 0.6f, 1e-5f);
  EXPECT_NEAR(ser.weights[1], 0.4f, 1e-5f);

  // 1D musical-time (`beat`: pulse/toggle/step/trigger), discrete tag switch (`@`),
  // and 3D sphere/linear_z Field signals.
  Layer beatDoc("shape");
  doc_set(*beatDoc.d, 0, "bpm", 120.0);  // 2 beats per second -> 0.5s/beat
  beatDoc.Say("signals",
              "scale_x = -1 1 beat toggle 2\n"
              "scale_y = 1 1.5 beat pulse 1\n"
              "shape @ star|cog|circle|polygon 0 1 beat step 1 0 4\n"
              "x = 0 100 field sphere 0 0 2");
  // At 120 BPM, div=2 -> 4 steps/sec (0.25s each): t=0.1 -> step 0 (-1), t=0.3 -> step 1 (+1).
  EXPECT_NEAR(doc_number(*beatDoc.d, 1, "scale_x", 0.10, 1.0), -1.0, 1e-5);
  EXPECT_NEAR(doc_number(*beatDoc.d, 1, "scale_x", 0.30, 1.0), 1.0, 1e-5);
  EXPECT_GT(doc_number(*beatDoc.d, 1, "scale_y", 0.01, 1.0), 1.4);
  EXPECT_LT(doc_number(*beatDoc.d, 1, "scale_y", 0.45, 1.0), 1.05);
  EXPECT_EQ(doc_sample(*beatDoc.d, 1, "shape", EvalCtx{0.10}, 0.0).word(), "star");
  EXPECT_EQ(doc_sample(*beatDoc.d, 1, "shape", EvalCtx{0.60}, 0.0).word(), "cog");
  EXPECT_EQ(doc_sample(*beatDoc.d, 1, "shape", EvalCtx{1.10}, 0.0).word(), "circle");
  EXPECT_EQ(doc_sample(*beatDoc.d, 1, "shape", EvalCtx{1.60}, 0.0).word(), "polygon");
  // 3D sphere field radius=2 centered at (0,0,0): z=1 -> 1 - 1/2 = 0.5 -> 50.
  EXPECT_NEAR(doc_number(*beatDoc.d, 1, "x", EvalCtx{0.0, 0, 1, 0.0, 0.0, 1.0}, 0.0),
              50.0, 1e-5);
}

TEST(Cards, PostSolverReadVelocityAndBoxMetrics) {
  Layer doc("shape");
  // Layer 1 moves along x from 0 to 4 over 1 second (vx = +4, speed = 4, angle = 0),
  // and scales from 1 to 2 (box_w = 1.0 -> 2.0, box_right = x + 0.5 * box_w).
  EXPECT_TRUE(doc_key(*doc.d, 1, "x", 0.0, 0.0));
  EXPECT_TRUE(doc_key(*doc.d, 1, "x", 1.0, 4.0));
  EXPECT_TRUE(doc_key(*doc.d, 1, "scale_x", 0.0, 1.0));
  EXPECT_TRUE(doc_key(*doc.d, 1, "scale_x", 1.0, 2.0));

  // Layer 2 reacts to Layer 1's Post-Solver speed, box_right, and angle via `solved` and `ref`.
  doc.Say("kind", "shape", 2);
  doc.Say("signals",
          "scale_x = 1 2 solved 1 speed 0 8\n"
          "x = 0 10 solved 1 box_right 0 10\n"
          "rotate = -180 180 ref 1 angle -180 180",
          2);

  // At t=0.5: x=2.0, scale_x=1.5 -> box_w=1.5, box_right=2.75; vx=4.0, speed=4.0 -> norm 0.5 -> scale_x=1.5.
  EXPECT_NEAR(doc_number(*doc.d, 2, "scale_x", 0.5, 1.0), 1.5, 1e-2);
  EXPECT_NEAR(doc_number(*doc.d, 2, "x", 0.5, 0.0), 2.75, 1e-2);
  EXPECT_NEAR(doc_number(*doc.d, 2, "rotate", 0.5, 0.0), 0.0, 1e-2);

  // Self-cycle guard: layer reading its own speed on x must not recurse infinitely.
  doc.Say("kind", "shape", 3);
  doc.Say("signals", "x = 0 5 solved 3 speed 0 10", 3);
  EXPECT_TRUE(std::isfinite(doc_number(*doc.d, 3, "x", 0.5, 0.0)));

  // M2: constant-velocity accel at t=0 must be ~0 (no 240*speed fake spike).
  doc.Say("kind", "shape", 4);
  doc.Say("signals", "y = -100 100 solved 1 accel -100 100", 4);
  EXPECT_NEAR(doc_number(*doc.d, 4, "y", 0.0, 0.0), 0.0, 1e-2);

  // H5: extreme beat div/cycle must stay finite without signed 64-bit overflow UB.
  doc.Say("kind", "shape", 5);
  doc.Say("signals", "x = 0 1 beat step 1e20 0 1e25", 5);
  const double extremeBeat = doc_number(*doc.d, 5, "x", 10.0, 0.0);
  EXPECT_TRUE(std::isfinite(extremeBeat));
  EXPECT_GE(extremeBeat, 0.0);
  EXPECT_LE(extremeBeat, 1.0);
}

TEST(Cards, ThreeDCompositingShadingIblAndDepthComposite) {
  Layer doc("solid");
  // Shadow catcher and holdout shading modes accept on solids and map to native .filamat files.
  EXPECT_TRUE(doc_say(*doc.d, 1, "shading", "shadow_catcher"));
  EXPECT_EQ(doc_word(*doc.d, 1, "shading"), "shadow_catcher");
  EXPECT_STREQ(surface_model("shadow_catcher"), "shadow_catcher.filamat");
  EXPECT_TRUE(doc_say(*doc.d, 1, "shading", "holdout"));
  EXPECT_EQ(doc_word(*doc.d, 1, "shading"), "holdout");
  EXPECT_STREQ(surface_model("holdout"), "holdout.filamat");

  // Per-layer IBL (`room`, `hdr_file`, `environment`, `environment_rotate`) and
  // light isolation (`use_scene_lights`) + `depth_composite` are valid on solids
  // and activate isolated offscreen rendering via `doc_own_fx`.
  doc.Say("kind", "solid", 2);
  EXPECT_FALSE(doc_own_fx(*doc.d, 2));
  EXPECT_TRUE(doc_say(*doc.d, 2, "room", "graffiti_shelter_2k"));
  EXPECT_TRUE(doc_set(*doc.d, 2, "environment", 1.5));
  EXPECT_TRUE(doc_set(*doc.d, 2, "environment_rotate", 45.0));
  EXPECT_TRUE(doc_set(*doc.d, 2, "use_scene_lights", 0.0));
  EXPECT_TRUE(doc_say(*doc.d, 2, "depth_composite", "z_merge"));
  EXPECT_TRUE(doc_own_fx(*doc.d, 2));
  EXPECT_EQ(doc_word(*doc.d, 2, "depth_composite"), "z_merge");
  EXPECT_TRUE(doc_say(*doc.d, 2, "depth_composite", "layer"));
  EXPECT_EQ(doc_word(*doc.d, 2, "depth_composite"), "layer");
}

TEST(Cards, LinkedGroupEachAppliesLocalTransformsOpacityAndEffects) {
  Layer doc("shape");
  // Layer 1: group (shape == "null"), Layer 2 & 3: independent unparented shapes.
  doc.Say("shape", "null", 1);
  doc.Say("kind", "shape", 2);
  doc.Say("shape", "rect", 2);
  doc.Say("kind", "shape", 3);
  doc.Say("shape", "circle", 3);

  // Group card exposes group_apply, group_mask, and group_links.
  EXPECT_NE(
      doc_cards_of(*doc.d, 1).find("Group: group_apply group_mask group_links"),
      std::string::npos);
  EXPECT_EQ(doc_words(*doc.d, 1, "group_apply"), "composite each");

  // Validation rejects self-link and non-existent layer IDs.
  EXPECT_FALSE(doc_say(*doc.d, 1, "group_links", "1"));
  EXPECT_FALSE(doc_say(*doc.d, 1, "group_links", "999"));
  EXPECT_TRUE(doc_say(*doc.d, 1, "group_links", "2 3"));

  // Under default composite mode, group holds its own FX and does not push to links.
  doc.Say("fx", "shelves/effects/key/matte_merge.wgsl", 1);
  EXPECT_TRUE(doc_holds_fx(*doc.d, 1));
  EXPECT_FALSE(doc_own_fx(*doc.d, 2));
  EXPECT_FALSE(doc_own_fx(*doc.d, 3));

  // Under each mode, group stops offscreen compositing and fans FX out to each linked member.
  EXPECT_TRUE(doc_say(*doc.d, 1, "group_apply", "each"));
  EXPECT_FALSE(doc_holds_fx(*doc.d, 1));
  EXPECT_FALSE(doc_own_fx(*doc.d, 1));
  EXPECT_TRUE(doc_own_fx(*doc.d, 2));
  EXPECT_TRUE(doc_own_fx(*doc.d, 3));

  // Linked members keep their own positions and apply group transforms around their own pivots.
  EXPECT_TRUE(doc_set(*doc.d, 2, "x", -1.0));
  EXPECT_TRUE(doc_set(*doc.d, 3, "x", 1.0));
  EXPECT_TRUE(doc_set(*doc.d, 1, "x", 0.5));
  EXPECT_TRUE(doc_set(*doc.d, 1, "rotate", 90.0));
  EXPECT_TRUE(doc_set(*doc.d, 1, "size", 2.0));
  EXPECT_TRUE(doc_set(*doc.d, 1, "opacity", 0.4));

  const auto m2 = doc_place(*doc.d, 2, 0.0);
  const auto m3 = doc_place(*doc.d, 3, 0.0);
  // Translation is relative per member without orbiting around the group origin.
  EXPECT_NEAR(m2[3].x, -0.5, 1e-4);
  EXPECT_NEAR(m3[3].x, 1.5, 1e-4);
  // Each member rotated 90 deg and scaled 2x about its own pivot.
  EXPECT_NEAR(m2[0].x, 0.0, 1e-4);
  EXPECT_NEAR(m2[0].y, 2.0, 1e-4);
  EXPECT_NEAR(m3[0].x, 0.0, 1e-4);
  EXPECT_NEAR(m3[0].y, 2.0, 1e-4);
  // Group opacity and visibility flow to linked members.
  EXPECT_NEAR(doc_group_opacity(*doc.d, 2, 0.0), 0.4, 1e-6);
  EXPECT_NEAR(doc_group_opacity(*doc.d, 3, 0.0), 0.4, 1e-6);
  EXPECT_TRUE(doc_set(*doc.d, 1, "visible", 0.0));
  EXPECT_NEAR(doc_group_opacity(*doc.d, 2, 0.0), 0.0, 1e-6);
}

TEST(Cards, EachGroupSignalsScatterAndEvolutionKeyframes) {
  Layer doc("shape");
  doc.Say("shape", "null", 1);
  doc.Say("kind", "shape", 2);
  doc.Say("shape", "rect", 2);
  doc.Say("kind", "shape", 3);
  doc.Say("shape", "circle", 3);
  EXPECT_TRUE(doc_say(*doc.d, 1, "group_apply", "each"));
  EXPECT_TRUE(doc_say(*doc.d, 1, "group_links", "2 3"));

  // Keyframeable Amount (0 -> 2.0 at t=0..1, held at 2.0 at t=2) and Evolution (0 at t=0..1, 1.5 at t=2).
  EXPECT_TRUE(doc_key(*doc.d, 1, "position_mod_amount", 0.0, 0.0));
  EXPECT_TRUE(doc_key(*doc.d, 1, "position_mod_amount", 1.0, 2.0));
  EXPECT_TRUE(doc_key(*doc.d, 1, "position_mod_amount", 2.0, 2.0));
  EXPECT_TRUE(doc_key(*doc.d, 1, "position_mod_phase", 1.0, 0.0));
  EXPECT_TRUE(doc_key(*doc.d, 1, "position_mod_phase", 2.0, 1.5));

  // Modulator properties appear in doc_moving / doc_has so timeline lanes auto-expose them.
  const std::string moving = doc_moving(*doc.d, 1);
  EXPECT_NE(moving.find("position_mod_amount"), std::string::npos);
  EXPECT_NE(moving.find("position_mod_phase"), std::string::npos);

  EXPECT_TRUE(
      doc_say(*doc.d, 1, "signals",
              "x + -1 1 wave noise 0 1.25 13.7 amt=position_mod_amount "
              "phase=position_mod_phase\n"
              "y + -1 1 wave noise 0 71.3 13.7 amt=position_mod_amount "
              "phase=position_mod_phase"));

  // At t=0 (Amount == 0), both members stay at their base origin.
  const auto m2_t0 = doc_place(*doc.d, 2, 0.0);
  const auto m3_t0 = doc_place(*doc.d, 3, 0.0);
  EXPECT_NEAR(m2_t0[3].x, 0.0, 1e-5);
  EXPECT_NEAR(m2_t0[3].y, 0.0, 1e-5);
  EXPECT_NEAR(m3_t0[3].x, 0.0, 1e-5);
  EXPECT_NEAR(m3_t0[3].y, 0.0, 1e-5);

  // At t=1 (Amount == 2.0, Speed == 0, Evolution == 0): static Scatter spreads members distinctly.
  const auto m2_t1 = doc_place(*doc.d, 2, 1.0);
  const auto m3_t1 = doc_place(*doc.d, 3, 1.0);
  EXPECT_GT(std::hypot(m2_t1[3].x - m3_t1[3].x, m2_t1[3].y - m3_t1[3].y), 0.1);
  EXPECT_LE(std::fabs(m2_t1[3].x), 2.0 + 1e-4);
  EXPECT_LE(std::fabs(m3_t1[3].x), 2.0 + 1e-4);

  // At t=2 (Amount stays 2.0, Evolution moves to 1.5): members animate within the same spread radius.
  const auto m2_t2 = doc_place(*doc.d, 2, 2.0);
  const auto m3_t2 = doc_place(*doc.d, 3, 2.0);
  EXPECT_GT(std::hypot(m2_t2[3].x - m2_t1[3].x, m2_t2[3].y - m2_t1[3].y), 0.05);
  EXPECT_GT(std::hypot(m3_t2[3].x - m3_t1[3].x, m3_t2[3].y - m3_t1[3].y), 0.05);
  EXPECT_LE(std::fabs(m2_t2[3].x), 2.0 + 1e-4);
  EXPECT_LE(std::fabs(m3_t2[3].x), 2.0 + 1e-4);
}

TEST(Cards, NoiseScatterCoversEffectsAndStandaloneMultiLayers) {
  Layer doc("shape");
  doc.Say("shape", "null", 1);
  doc.Say("kind", "shape", 2);
  doc.Say("shape", "rect", 2);
  doc.Say("kind", "shape", 3);
  doc.Say("shape", "circle", 3);
  EXPECT_TRUE(doc_say(*doc.d, 1, "group_apply", "each"));
  EXPECT_TRUE(doc_say(*doc.d, 1, "group_links", "2 3"));

  // 1) Each-group effect parameter (instance-prefixed) scatters per member via doc_each_eval_ctx.
  EXPECT_TRUE(doc_set(*doc.d, 1, "a1b2c3:effect_opacity", 0.5));
  EXPECT_TRUE(doc_key(*doc.d, 1, "a1b2c3:effect_opacity_mod_amount", 0.0, 0.4));
  EXPECT_TRUE(doc_key(*doc.d, 1, "a1b2c3:effect_opacity_mod_phase", 0.0, 0.0));
  EXPECT_TRUE(doc_key(*doc.d, 1, "a1b2c3:effect_opacity_mod_phase", 1.0, 2.0));
  EXPECT_TRUE(doc_say(
      *doc.d, 1, "signals",
      "a1b2c3:effect_opacity + -1 1 wave noise 0 1.25 13.7 "
      "amt=a1b2c3:effect_opacity_mod_amount "
      "phase=a1b2c3:effect_opacity_mod_phase"));

  const EvalCtx ctx2_t0 = doc_each_eval_ctx(*doc.d, 1, 2, 0.0);
  const EvalCtx ctx3_t0 = doc_each_eval_ctx(*doc.d, 1, 3, 0.0);
  EXPECT_EQ(ctx2_t0.index, 0);
  EXPECT_EQ(ctx3_t0.index, 1);
  EXPECT_EQ(ctx2_t0.count, 2);
  const double fx2_t0 =
      doc_number(*doc.d, 1, "a1b2c3:effect_opacity", ctx2_t0, 0.5);
  const double fx3_t0 =
      doc_number(*doc.d, 1, "a1b2c3:effect_opacity", ctx3_t0, 0.5);
  EXPECT_GT(std::fabs(fx2_t0 - fx3_t0), 0.02);

  const EvalCtx ctx2_t1 = doc_each_eval_ctx(*doc.d, 1, 2, 1.0);
  const double fx2_t1 =
      doc_number(*doc.d, 1, "a1b2c3:effect_opacity", ctx2_t1, 0.5);
  EXPECT_GT(std::fabs(fx2_t1 - fx2_t0), 0.02);

  // 2) Standalone multi-selected layers with identical Noise pipes scatter via layer ID.
  EXPECT_TRUE(doc_set(*doc.d, 2, "round", 0.25));
  EXPECT_TRUE(doc_set(*doc.d, 3, "round", 0.25));
  EXPECT_TRUE(doc_set(*doc.d, 2, "round_mod_amount", 0.2));
  EXPECT_TRUE(doc_set(*doc.d, 3, "round_mod_amount", 0.2));
  const char* samePipe =
      "round + -1 1 wave noise 0 1.25 13.7 amt=round_mod_amount "
      "phase=round_mod_phase";
  EXPECT_TRUE(doc_say(*doc.d, 2, "signals", samePipe));
  EXPECT_TRUE(doc_say(*doc.d, 3, "signals", samePipe));
  const double r2 = doc_number(*doc.d, 2, "round", 0.0, 0.25);
  const double r3 = doc_number(*doc.d, 3, "round", 0.0, 0.25);
  EXPECT_GT(std::fabs(r2 - r3), 0.01);

  // 3) Member-owned property (`points`) dropped onto an Each Group scatters per member via universal passthrough.
  EXPECT_TRUE(doc_set(*doc.d, 2, "points", 5.0));
  EXPECT_TRUE(doc_set(*doc.d, 3, "points", 5.0));
  EXPECT_TRUE(doc_key(*doc.d, 1, "points_mod_amount", 0.0, 3.0));
  EXPECT_TRUE(doc_say(
      *doc.d, 1, "signals",
      "points + -1 1 wave noise 0 1.25 13.7 amt=points_mod_amount "
      "phase=points_mod_phase"));
  const double p2 = doc_number(*doc.d, 2, "points", 0.0, 5.0);
  const double p3 = doc_number(*doc.d, 3, "points", 0.0, 5.0);
  EXPECT_GT(std::fabs(p2 - p3), 0.1);
}

TEST(Cards, GroupingInsideSingleActPreservesMemberWorldPositions) {
  Layer doc("shape");
  const int s1 = doc_add(*doc.d, "shape", "rect");
  const int s2 = doc_add(*doc.d, "shape", "rect");
  ASSERT_GT(s1, 0);
  ASSERT_GT(s2, 0);
  EXPECT_TRUE(doc_set(*doc.d, s1, "x", -0.8));
  EXPECT_TRUE(doc_set(*doc.d, s1, "y", 0.5));
  EXPECT_TRUE(doc_set(*doc.d, s2, "x", -0.4));
  EXPECT_TRUE(doc_set(*doc.d, s2, "y", 0.3));
  // Ensure existing layers are in d.on_stage.shown just like an open project.
  doc.d->on_stage.shown[s1] = {};
  doc.d->on_stage.shown[s2] = {};

  // Reproduce Cmd+G (command_layers.dart): create Group, place at centroid,
  // and parent children all within one doc_act before doc_match populates shown.
  doc_act(*doc.d);
  const int g = doc_add(*doc.d, "shape", "null");
  ASSERT_GT(g, 0);
  EXPECT_TRUE(doc_set(*doc.d, g, "x", -0.6));
  EXPECT_TRUE(doc_set(*doc.d, g, "y", 0.4));
  EXPECT_TRUE(doc_set(*doc.d, s1, "parent", (double)g));
  EXPECT_TRUE(doc_set(*doc.d, s2, "parent", (double)g));
  EXPECT_TRUE(doc_acted(*doc.d));

  // Simulate post-transaction doc_match bringing the new Group into shown.
  doc.d->on_stage.shown[g] = {};

  const auto p1 = doc_place(*doc.d, s1, 0.0);
  const auto p2 = doc_place(*doc.d, s2, 0.0);
  EXPECT_NEAR(p1[3].x, -0.8, 1e-5);
  EXPECT_NEAR(p1[3].y, 0.5, 1e-5);
  EXPECT_NEAR(p2[3].x, -0.4, 1e-5);
  EXPECT_NEAR(p2[3].y, 0.3, 1e-5);

  // Switching the Group from Composite to Each must also preserve member positions.
  EXPECT_TRUE(doc_say(*doc.d, g, "group_apply", "each"));
  const auto e1 = doc_place(*doc.d, s1, 0.0);
  const auto e2 = doc_place(*doc.d, s2, 0.0);
  EXPECT_NEAR(e1[3].x, -0.8, 1e-5);
  EXPECT_NEAR(e1[3].y, 0.5, 1e-5);
  EXPECT_NEAR(e2[3].x, -0.4, 1e-5);
  EXPECT_NEAR(e2[3].y, 0.3, 1e-5);

  // Asymmetric negative Noise range (min=x_mod_min amt=x_mod_amount) maps strictly into [lo, hi].
  EXPECT_TRUE(doc_set(*doc.d, g, "x_mod_min", -3.0));
  EXPECT_TRUE(doc_set(*doc.d, g, "x_mod_amount", -1.0));
  EXPECT_TRUE(doc_say(
      *doc.d, g, "signals",
      "x + -1 1 wave noise 0 1.25 13.7 min=x_mod_min amt=x_mod_amount "
      "phase=x_mod_phase"));
  const auto n1 = doc_place(*doc.d, s1, 0.0);
  const auto n2 = doc_place(*doc.d, s2, 0.0);
  const double dx1 = n1[3].x - (-0.8);
  const double dx2 = n2[3].x - (-0.4);
  EXPECT_GE(dx1, -3.0 - 1e-4);
  EXPECT_LE(dx1, -1.0 + 1e-4);
  EXPECT_GE(dx2, -3.0 - 1e-4);
  EXPECT_LE(dx2, -1.0 + 1e-4);
  EXPECT_GT(std::fabs(dx1 - dx2), 0.01);
}

TEST(Cards, EachGroupHeldHoverPreviewInvalidatesAndRestores) {
  Layer doc("shape");
  const int gid = doc_add(*doc.d, "shape", "null");
  const int member = doc_add(*doc.d, "shape", "rect");
  ASSERT_GT(gid, 0);
  ASSERT_GT(member, 0);
  EXPECT_TRUE(doc_say(*doc.d, gid, "group_apply", "each"));
  EXPECT_TRUE(doc_say(*doc.d, gid, "group_links", std::to_string(member).c_str()));
  EXPECT_TRUE(doc_set(*doc.d, gid, "round_mod_min", 0.0));
  EXPECT_TRUE(doc_set(*doc.d, gid, "round_mod_amount", 0.2));
  EXPECT_TRUE(doc_say(
      *doc.d, gid, "signals",
      "round + -1 1 wave noise 0.25 7.5 13.7 min=round_mod_min "
      "amt=round_mod_amount phase=round_mod_phase"));

  const double beforeHover = doc_number(*doc.d, member, "round", 0.0, 0.0);
  doc.d->held.layer = gid;
  doc.d->held.said["signals"] =
      "round + 0.5 0.5 wave noise 0 1.25 13.7";
  const double duringHover = doc_number(*doc.d, member, "round", 0.0, 0.0);
  EXPECT_NEAR(duringHover, 0.5, 1e-4)
      << "gid=" << gid << " beforeHover=" << beforeHover;
  doc.d->held.said.clear();
  doc.d->held.layer = 0;
  const double afterHover = doc_number(*doc.d, member, "round", 0.0, 0.0);
  EXPECT_NEAR(afterHover, beforeHover, 1e-6);
}

TEST(Cards, FieldLayerFollowEachWordMorphAndTimedTextStyles) {
  Layer doc("shape");
  // Layer 1: Each group, Layer 2 & 3: members, Layer 4: moving field effector Null.
  doc.Say("shape", "null", 1);
  doc.Say("kind", "shape", 2);
  doc.Say("shape", "rect", 2);
  doc.Say("fill", "#000000", 2);
  doc.Say("kind", "shape", 3);
  doc.Say("shape", "rect", 3);
  doc.Say("fill", "#000000", 3);
  doc.Say("kind", "shape", 4);
  doc.Say("shape", "null", 4);
  EXPECT_TRUE(doc_say(*doc.d, 1, "group_apply", "each"));
  EXPECT_TRUE(doc_say(*doc.d, 1, "group_links", "2 3"));

  // Member 2 sits at x=0, member 3 sits at x=2. Effector 4 sits at x=0 (radius 1.0).
  EXPECT_TRUE(doc_set(*doc.d, 2, "x", 0.0));
  EXPECT_TRUE(doc_set(*doc.d, 3, "x", 2.0));
  EXPECT_TRUE(doc_set(*doc.d, 4, "x", 0.0));
  EXPECT_TRUE(doc_set(*doc.d, 1, "opacity", 0.0));
  EXPECT_TRUE(doc_say(
      *doc.d, 1, "signals",
      "opacity + 0 1 field radial layer:4 1.0\n"
      "fill ~ linear #ffffff 0 1 field radial layer:4 1.0"));

  // Member 2 is at effector center -> opacity=1, fill morphed near white.
  // Member 3 is outside radius -> opacity=0, fill stays black.
  EXPECT_NEAR(doc_group_opacity(*doc.d, 2, 0.0), 1.0, 1e-4);
  EXPECT_NEAR(doc_group_opacity(*doc.d, 3, 0.0), 0.0, 1e-4);
  EXPECT_NE(doc_word_at(*doc.d, 2, "fill", 0.0), "#000000");
  EXPECT_EQ(doc_word_at(*doc.d, 3, "fill", 0.0), "#000000");

  // Audio band syntax parses cleanly alongside legacy syntax.
  doc.Say("kind", "shape", 5);
  EXPECT_TRUE(doc_say(*doc.d, 5, "signals",
                      "x + 0 10 audio bass 0 1.5 0.05\n"
                      "y + 0 10 audio onset 0 1.5 0.04"));
  EXPECT_TRUE(std::isfinite(doc_number(*doc.d, 5, "x", 0.5, 0.0)));
  EXPECT_TRUE(std::isfinite(doc_number(*doc.d, 5, "y", 0.5, 0.0)));

  // Timed `text_styles` word keyframes animate lyric emphasis per beat.
  doc.Say("kind", "text", 6);
  EXPECT_TRUE(doc_say(*doc.d, 6, "text", "Hello World"));
  EXPECT_TRUE(doc_key_word(*doc.d, 6, "text_styles", 0.0,
                           "0 5 color: #ff0000", "step"));
  EXPECT_TRUE(doc_key_word(*doc.d, 6, "text_styles", 1.0,
                           "6 5 color: #00ff00", "step"));
  bool moves = false;
  EXPECT_EQ(doc_text_styles_shown(*doc.d, 6, 0.25, &moves),
            "0 5 color: #ff0000");
  EXPECT_TRUE(moves);
  EXPECT_EQ(doc_text_styles_shown(*doc.d, 6, 1.25, &moves),
            "6 5 color: #00ff00");

  // Vision signal source parses and evaluates safely even without footage pixels.
  doc.Say("kind", "shape", 7);
  EXPECT_TRUE(doc_say(*doc.d, 7, "signals",
                      "x + -100 100 vision 2 face_x 0 1\n"
                      "y + -100 100 vision 2 track_dx -200 200"));
  EXPECT_TRUE(std::isfinite(doc_number(*doc.d, 7, "x", 0.0, 0.0)));
  EXPECT_TRUE(std::isfinite(doc_number(*doc.d, 7, "y", 0.0, 0.0)));
}

TEST(Cards, EachGroupRigidBodyStaggerAndBakeBodies) {
  Layer doc("shape");
  // Layer 1: Each group with rigid_body.js; Layers 2 & 3: member shapes.
  doc.Say("shape", "null", 1);
  doc.Say("kind", "shape", 2);
  doc.Say("shape", "rect", 2);
  doc.Say("kind", "shape", 3);
  doc.Say("shape", "circle", 3);
  EXPECT_TRUE(doc_say(*doc.d, 1, "group_apply", "each"));
  EXPECT_TRUE(doc_say(*doc.d, 1, "group_links", "2 3"));
  EXPECT_TRUE(doc_set(*doc.d, 2, "y", 1.0));
  EXPECT_TRUE(doc_set(*doc.d, 3, "y", 1.0));
  EXPECT_TRUE(doc_set(*doc.d, 2, "duration", 1.0));
  EXPECT_TRUE(doc_set(*doc.d, 3, "duration", 1.0));

  const std::string rb = "shelves/expressions/rigid_body.js";
  doc.Say("fx", rb.c_str(), 1);
  EXPECT_TRUE(doc_set(*doc.d, 1, "js_release", 0.0));
  EXPECT_TRUE(doc_set(*doc.d, 1, "js_stagger", 0.5));
  EXPECT_TRUE(doc_set(*doc.d, 1, "js_mass", 1.0));

  // Register layers in on_stage.shown as doc_evaluate does.
  doc.d->on_stage.shown[1] = {};
  doc.d->on_stage.shown[2] = {};
  doc.d->on_stage.shown[3] = {};

  // The Each group itself must NOT become a dummy rigid body, while its members do.
  EXPECT_TRUE(doc_copies_laid(*doc.d, 1, 1, 0.0).empty());
  const auto laid2 = doc_copies_laid(*doc.d, 2, 1, 0.25);
  const auto laid3 = doc_copies_laid(*doc.d, 3, 1, 0.25);
  ASSERT_EQ(laid2.size(), 1u);
  ASSERT_EQ(laid3.size(), 1u);
  // Member 0 (layer 2) released at t=0 -> mass=1; Member 1 (layer 3) waits until t=0.5 -> mass=0.
  EXPECT_GT(laid2[0].mass, 0.5);
  EXPECT_NEAR(laid3[0].mass, 0.0, 1e-6);

  // At t=0.4s: layer 2 has fallen under gravity; layer 3 is still kinematic at y=1.0.
  const DocBodyTelemetry tel2 = doc_body_telemetry(*doc.d, 2, 0, 0.4);
  const DocBodyTelemetry tel3 = doc_body_telemetry(*doc.d, 3, 0, 0.4);
  ASSERT_TRUE(tel2.valid);
  ASSERT_TRUE(tel3.valid);
  EXPECT_LT(tel2.y, 0.95);
  EXPECT_NEAR(tel3.y, 1.0, 1e-3);

  // Baking the Each group keys member transforms and mutes rigid_body.js on the group.
  EXPECT_TRUE(doc_bake_bodies(*doc.d, 1));
  EXPECT_GT(doc_keys(*doc.d, 2, "y"), 5);
  EXPECT_GT(doc_keys(*doc.d, 3, "y"), 5);
  EXPECT_NE(doc_word(*doc.d, 1, "fx_off").find("Rigid Body"), std::string::npos);
}

TEST(Cards, ExposedPrecompControlsAndLottieTextSlots) {
  Layer doc("shape");
  // Create real layer table rows so doc_preset_paste allocates fresh IDs > 3.
  const int g = doc_add(*doc.d, "shape", "null");
  const int s = doc_add(*doc.d, "shape", "rect");
  const int t = doc_add(*doc.d, "text", "Original");
  ASSERT_GT(g, 0);
  ASSERT_GT(s, g);
  ASSERT_GT(t, s);
  EXPECT_TRUE(doc_set(*doc.d, s, "parent", (double)g));
  EXPECT_TRUE(doc_set(*doc.d, t, "parent", (double)g));
  EXPECT_TRUE(doc_set(*doc.d, s, "round", 0.1));

  // Publish child shape's `round` and child text's `text` onto Group `g`.
  const std::string expSpec =
      "pub_round " + std::to_string(s) + " round Corner Radius\n" +
      "pub_title " + std::to_string(t) + " text Headline";
  EXPECT_TRUE(doc_say(*doc.d, g, "exposed", expSpec.c_str()));

  // Group shows a top "Controls:" card and delegates schema/range/shown metadata.
  const std::string cards = doc_cards_of(*doc.d, g);
  EXPECT_EQ(cards.rfind("Controls: pub_round pub_title", 0), 0u) << cards;
  double lo = 0, hi = 0;
  EXPECT_TRUE(doc_range(*doc.d, g, "pub_round", &lo, &hi));
  EXPECT_NEAR(hi, 0.5, 1e-6);
  const DocShown* shown = doc_shown_of(*doc.d, "pub_round");
  ASSERT_NE(shown, nullptr);
  EXPECT_STREQ(shown->label, "Corner Radius");

  // Editing & keyframing `pub_*` on Group drives child layers transparently.
  EXPECT_TRUE(doc_key(*doc.d, g, "pub_round", 0.0, 0.2));
  EXPECT_TRUE(doc_key(*doc.d, g, "pub_round", 1.0, 0.4));
  EXPECT_NEAR(doc_number(*doc.d, s, "round", 0.5, 0.0), 0.3, 1e-5);
  EXPECT_TRUE(doc_say(*doc.d, g, "pub_title", "PV Title"));
  EXPECT_EQ(doc_word(*doc.d, t, "text"), "PV Title");
  EXPECT_EQ(doc_word_at(*doc.d, t, "text", 0.0), "PV Title");

  // Saving Group as a whole Element preset and pasting remaps `exposed` child IDs.
  const std::filesystem::path tmp =
      std::filesystem::temp_directory_path() / "motolii_exposed_test.motolii";
  EXPECT_TRUE(doc_preset_save(*doc.d, g, tmp.generic_string().c_str(), true));
  const int pastedGroup =
      doc_preset_paste(*doc.d, tmp.generic_string().c_str(), 0.0);
  std::error_code ec;
  std::filesystem::remove(tmp, ec);
  ASSERT_GT(pastedGroup, t);
  const auto pastedSlots = doc_exposed_slots(*doc.d, pastedGroup);
  ASSERT_EQ(pastedSlots.size(), 2u);
  EXPECT_NE(pastedSlots[0].child_layer, s);
  EXPECT_GT(pastedSlots[0].child_layer, t);
  EXPECT_TRUE(doc_set(*doc.d, pastedGroup, "pub_round", 0.45));
  EXPECT_NEAR(doc_number(*doc.d, pastedSlots[0].child_layer, "round", 0.0, 0.0),
              0.45, 1e-5);

  // Lottie text slot extraction & JSON override keeps author style fields intact.
  const std::filesystem::path lottieFile =
      std::filesystem::temp_directory_path() / "motolii_text_slot_test.json";
  {
    std::ofstream f(lottieFile);
    f << R"({"slots":{"headline":{"p":{"k":[{"t":0,"s":{"t":"Default","s":48,"f":"Inter"}}]}},"accent":{"p":{"a":0,"k":[1,0,0,1]}}}})";
  }
  const auto lp = lottie_parameters(lottieFile.generic_string());
  std::filesystem::remove(lottieFile, ec);
  ASSERT_GE(lp.size(), 5u);
  EXPECT_EQ(lp[0].kind, "text");
  EXPECT_EQ(lp[0].name, "headline");
  std::vector<double> vals(lp.size(), 0.0);
  std::vector<std::string> txts(lp.size());
  for (size_t i = 0; i < lp.size(); ++i) vals[i] = lp[i].usual;
  txts[0] = "Chorus Hook";
  const std::string slotJson = lottie_slots_json(lp, vals, txts);
  EXPECT_NE(slotJson.find("\"headline\""), std::string::npos) << slotJson;
  EXPECT_NE(slotJson.find("\"Chorus Hook\""), std::string::npos) << slotJson;
  EXPECT_NE(slotJson.find("\"Inter\""), std::string::npos) << slotJson;
}

TEST(Cards, UnifiedSignalsEnvironmentDefaultsAndShapeKinds) {
  Layer st("shape");
  Stage dummy{1280, 720};
  st.d->stage = &dummy;
  st.d->act.depth = 1;
  st.d->act.together = true;
  sqlite3_exec(st.d->file,
               "create table layer(id integer primary key);"
               "insert into layer(id) values(1);",
               nullptr, nullptr, nullptr);

  // `wave` shape and `.exr` environment resolve cleanly via doc_kind_of.
  EXPECT_STREQ(doc_kind_of("wave"), "shape");
  EXPECT_STREQ(doc_kind_of("/tmp/sky.exr"), "environment");

  // Environment layer has visible, name, fx, signals; no Transform/z/parent; .exr sets hdr_file.
  const int envId = doc_add(*st.d, "", "/tmp/sky.exr");
  ASSERT_GT(envId, 0) << st.d->error;
  EXPECT_EQ(doc_word(*st.d, envId, "hdr_file"), "/tmp/sky.exr");
  EXPECT_EQ(doc_word(*st.d, envId, "behind"), "hdr");
  EXPECT_TRUE(doc_knows(*st.d, envId, "visible"));
  EXPECT_TRUE(doc_knows(*st.d, envId, "name"));
  EXPECT_TRUE(doc_knows(*st.d, envId, "fx"));
  EXPECT_TRUE(doc_knows(*st.d, envId, "signals"));
  EXPECT_FALSE(doc_knows(*st.d, envId, "z"));
  EXPECT_FALSE(doc_knows(*st.d, envId, "parent"));
  std::string envMore;
  const std::string envCards = doc_cards_of(*st.d, envId, &envMore);
  EXPECT_EQ(envCards.find("Transform\n"), std::string::npos) << envCards;

  // Signals work on Stage (0), Light, Camera, and Environment layers uniformly.
  const int camId = doc_add(*st.d, "camera", "");
  const int lightId = doc_add(*st.d, "light", "point");
  ASSERT_GT(camId, 0);
  ASSERT_GT(lightId, 0);
  EXPECT_TRUE(doc_say(*st.d, 0, "signals", "environment + 0 0.5 wave sine 1.0 0.0"));
  EXPECT_TRUE(doc_say(*st.d, camId, "signals", "distance + 0 0.5 wave sine 1.0 0.0"));
  EXPECT_TRUE(doc_say(*st.d, lightId, "signals", "intensity + 0 0.5 wave sine 1.0 0.0"));
  EXPECT_TRUE(doc_say(*st.d, envId, "signals", "environment + 0 0.5 wave sine 1.0 0.0"));
  EXPECT_TRUE(doc_has_signals(*st.d, 0));
  EXPECT_TRUE(doc_has_signals(*st.d, camId));
  EXPECT_TRUE(doc_has_signals(*st.d, lightId));
  EXPECT_TRUE(doc_has_signals(*st.d, envId));
  // Stage (0) signal actually evaluates on doc_number!
  EXPECT_NEAR(doc_number(*st.d, 0, "environment", 0.25, 1.0), 1.5, 1e-4);

  // doc_usual / doc_usual_on match evaluator defaults (no UI vs render inversion).
  const int shape25 = doc_add(*st.d, "shape", "rect");
  ASSERT_GT(shape25, 0);
  EXPECT_NEAR(doc_usual_on(*st.d, shape25, "post_process"), 1.0, 1e-6);
  EXPECT_TRUE(doc_say(*st.d, shape25, "space", "2d"));
  EXPECT_NEAR(doc_usual_on(*st.d, shape25, "post_process"), 0.0, 1e-6);
  EXPECT_NEAR(doc_usual(*st.d, "use_scene_lights"), 1.0, 1e-6);
  EXPECT_NEAR(doc_usual(*st.d, "bevel_depth"), 12.0, 1e-6);
  EXPECT_NEAR(doc_usual(*st.d, "head_size"), 4.0, 1e-6);
  EXPECT_NEAR(doc_usual(*st.d, "avoid_pad"), 0.3, 1e-6);
  EXPECT_NEAR(doc_usual(*st.d, "text_bg_pad_x"), 0.35, 1e-6);
  EXPECT_NEAR(doc_usual(*st.d, "text_bg_pad_y"), 0.18, 1e-6);
  EXPECT_NEAR(doc_usual(*st.d, "text_bg_radius"), 0.20, 1e-6);

  st.d->stage = nullptr;
}

TEST(Cards, CameraParentRotationEachWorldCtxAndSignalSafeStageDrag) {
  Layer doc("shape");
  Stage dummy{1280, 720};
  doc.d->stage = &dummy;
  doc.d->act.depth = 1;
  doc.d->act.together = true;
  sqlite3_exec(doc.d->file,
               "create table layer(id integer primary key);"
               "insert into layer(id) values(1);",
               nullptr, nullptr, nullptr);

  // 1. Camera parented to a Null rotated 90° around Y orbits eye along +X.
  const int rig = doc_add(*doc.d, "shape", "null");
  const int cam = doc_add(*doc.d, "camera", "");
  ASSERT_GT(rig, 0);
  ASSERT_GT(cam, 0);
  EXPECT_TRUE(doc_set(*doc.d, rig, "rotate_y", 90.0));
  EXPECT_TRUE(doc_set(*doc.d, cam, "parent", (double)rig));
  const DocViewCamera vc = doc_view_camera_of(*doc.d, cam, 0.0);
  EXPECT_NEAR(vc.eye.x, kStageBack, 1e-4);
  EXPECT_NEAR(vc.eye.z, 0.0, 1e-4);

  // 2. doc_each_eval_ctx returns world coords (parent + local), matching place.cpp.
  const int grp = doc_add(*doc.d, "shape", "null");
  const int pNull = doc_add(*doc.d, "shape", "null");
  const int child = doc_add(*doc.d, "shape", "rect");
  EXPECT_TRUE(doc_say(*doc.d, grp, "group_apply", "each"));
  EXPECT_TRUE(doc_set(*doc.d, pNull, "x", 3.0));
  EXPECT_TRUE(doc_set(*doc.d, child, "parent", (double)pNull));
  EXPECT_TRUE(doc_set(*doc.d, child, "x", 1.5));
  EXPECT_TRUE(doc_say(*doc.d, grp, "group_links", std::to_string(child).c_str()));
  const EvalCtx ectx = doc_each_eval_ctx(*doc.d, grp, child, 0.0);
  EXPECT_NEAR(ectx.x, 4.5, 1e-4);

  // 3. Stage "place" drag on a signal-driven layer edits Base(t) without signal warp.
  const int sigLayer = doc_add(*doc.d, "shape", "rect");
  EXPECT_TRUE(doc_set(*doc.d, sigLayer, "x", 1.0));
  EXPECT_TRUE(doc_say(*doc.d, sigLayer, "signals", "x + 0 2.0 wave sine 1.0 0.0"));
  // At t=0.25, wave sine(0.25)=1.0, so signal adds +2.0 (shown x = 3.0, Base = 1.0).
  dummy.now = 0.25;
  EXPECT_NEAR(doc_number(*doc.d, sigLayer, "x", 0.25, 0.0), 3.0, 1e-4);
  doc.d->act.depth = 0;
  doc.d->act.together = false;
  const bool prevDefer = doc_carry_defer_set(true);
  ASSERT_TRUE(doc_hold(*doc.d, sigLayer));
  ASSERT_TRUE(doc_carry(*doc.d, "place", 0.0, 0.0));
  // Zero pointer drag must keep Base(t) at 1.0 (NOT warp Base to 3.0!).
  EXPECT_NEAR(doc.d->held.tried["x"], 1.0, 1e-4);
  doc_carry_defer_set(prevDefer);
  doc_carry_defer_take();
  doc.d->held = {};

  // 4. doc_pivot writes dp.z on a 3D-tilted layer so depth stays pinned.
  doc.d->act.depth = 1;
  doc.d->act.together = true;
  const int tilted = doc_add(*doc.d, "shape", "rect");
  EXPECT_TRUE(doc_set(*doc.d, tilted, "rotate_y", 90.0));
  EXPECT_TRUE(doc_pivot(*doc.d, tilted, 1.0, 0.0));
  EXPECT_GT(std::fabs(doc_literal(*doc.d, tilted, "z", 0.0, 0.0)), 0.1);

  doc.d->stage = nullptr;
}

TEST(Cards, TextContentKeyframingLifecycle) {
  Layer doc("text");
  Stage dummy{1280, 720};
  dummy.now = 0.0;
  doc.d->stage = &dummy;
  doc.d->act.depth = 1;
  doc.d->act.together = true;
  sqlite3_exec(doc.d->file,
               "create table layer(id integer primary key);"
               "insert into layer(id) values(1);",
               nullptr, nullptr, nullptr);

  const int txt = doc_add(*doc.d, "text", "Helvetica");
  ASSERT_GT(txt, 0);
  ASSERT_TRUE(doc_say(*doc.d, txt, "text", "First"));
  EXPECT_NE((" " + doc_moving(*doc.d, txt) + " ").find(" text "),
            std::string::npos);
  EXPECT_EQ(doc_word_at(*doc.d, txt, "text", 0.0), "First");

  // Keyframe at t = 0.0, then advance playhead to t = 1.0 and edit text via doc_say.
  ASSERT_TRUE(doc_key_here(*doc.d, txt, "text", 0.0));
  EXPECT_EQ(doc_keys(*doc.d, txt, "text"), 1);

  dummy.now = 1.0;
  ASSERT_TRUE(doc_say(*doc.d, txt, "text", "Second"));
  EXPECT_EQ(doc_keys(*doc.d, txt, "text"), 2);
  EXPECT_EQ(doc_word_at(*doc.d, txt, "text", 0.0), "First");
  EXPECT_EQ(doc_word_at(*doc.d, txt, "text", 0.5), "First");
  EXPECT_EQ(doc_word_at(*doc.d, txt, "text", 1.0), "Second");
  EXPECT_EQ(doc_word_at(*doc.d, txt, "text", 2.0), "Second");

  // Unkey at t = 1.0 leaves 1 key; unkey at t = 0.0 collapses cleanly to static word.
  ASSERT_TRUE(doc_unkey(*doc.d, txt, "text", 1.0));
  EXPECT_EQ(doc_keys(*doc.d, txt, "text"), 1);
  ASSERT_TRUE(doc_unkey(*doc.d, txt, "text", 0.0));
  EXPECT_EQ(doc_keys(*doc.d, txt, "text"), 0);
  EXPECT_EQ(doc_word(*doc.d, txt, "text"), "First");

  // Re-key and test doc_stay at t = 1.0 keeps "Second" as static value.
  ASSERT_TRUE(doc_key_here(*doc.d, txt, "text", 0.0));
  dummy.now = 1.0;
  ASSERT_TRUE(doc_say(*doc.d, txt, "text", "Second"));
  ASSERT_TRUE(doc_stay(*doc.d, txt, "text", 1.0));
  EXPECT_EQ(doc_keys(*doc.d, txt, "text"), 0);
  EXPECT_EQ(doc_word(*doc.d, txt, "text"), "Second");

  doc.d->stage = nullptr;
}

TEST(Cards, NullGroupScaleZKeyingAndPeerUniform3DDragPreserveDepth) {
  Layer doc("shape");
  Stage dummy{1280, 720};
  dummy.now = 0.0;
  doc.d->stage = &dummy;
  doc.d->act.depth = 1;
  doc.d->act.together = true;
  sqlite3_exec(doc.d->file,
               "create table layer(id integer primary key);"
               "insert into layer(id) values(1);",
               nullptr, nullptr, nullptr);

  // 1. Null group & video default scale_z is 1.0 (not 0.0), while extrudable
  // shapes default to 0.0. Keying scale_z on a Null preserves 3D child depth.
  const int grp = doc_add(*doc.d, "shape", "null");
  const int child = doc_add(*doc.d, "solid", "cube");
  const int flatRect = doc_add(*doc.d, "shape", "rect");
  ASSERT_GT(grp, 0);
  ASSERT_GT(child, 0);
  ASSERT_GT(flatRect, 0);
  EXPECT_NEAR(doc_usual_on(*doc.d, grp, "scale_z"), 1.0, 1e-6);
  EXPECT_NEAR(doc_usual_on(*doc.d, flatRect, "scale_z"), 0.0, 1e-6);
  ASSERT_TRUE(doc_set(*doc.d, child, "parent", (double)grp));
  ASSERT_TRUE(doc_set(*doc.d, child, "z", 2.0));
  const double zBefore = (doc_place(*doc.d, child, 0.0) * filament::math::double4{0, 0, 0, 1}).z;
  ASSERT_TRUE(doc_key_here(*doc.d, grp, "scale_z", 0.0));
  EXPECT_FALSE(doc_extruded(*doc.d, grp, 0.0));
  const double zAfter = (doc_place(*doc.d, child, 0.0) * filament::math::double4{0, 0, 0, 1}).z;
  EXPECT_NEAR(zAfter, zBefore, 1e-4);

  // 2. Multi-select uniform3d scale drag with a solid lead + flat peer does not
  // pollute the flat peer's scale_z.
  doc.d->act.depth = 0;
  doc.d->act.together = false;
  const bool prevDefer = doc_carry_defer_set(true);
  ASSERT_TRUE(doc_hold_layers(*doc.d, child, {flatRect}));
  doc.d->held.from[" grip x"] = 700.0;
  doc.d->held.from[" grip y"] = 360.0;
  doc.d->held.from[" pivot x"] = 640.0;
  doc.d->held.from[" pivot y"] = 360.0;
  doc.d->held.from[" turned"] = 0.0;
  doc.d->held.from[" uniform3d"] = 1.0;
  ASSERT_TRUE(doc_carry(*doc.d, "scale", 760.0, 360.0));
  ASSERT_EQ(doc.d->held.peers.size(), 1u);
  EXPECT_EQ(doc.d->held.peers[0].tried.count("scale_z"), 0u);
  doc_carry_defer_set(prevDefer);
  doc_carry_defer_take();
  doc.d->held = {};

  doc.d->stage = nullptr;
}

TEST(Cards, SpecFixesSolidDefault3DUnlitOptOutShapeDefaultsAndPerspectiveContinuity) {
  Layer doc("shape");
  Stage dummy{1280, 720};
  dummy.now = 0.0;
  doc.d->stage = &dummy;
  doc.d->act.depth = 1;
  doc.d->act.together = true;
  sqlite3_exec(doc.d->file,
               "create table layer(id integer primary key);"
               "insert into layer(id) values(1);",
               nullptr, nullptr, nullptr);

  // 1. Solids default to 3D space while flat shapes default to 2.5D.
  const int cube = doc_add(*doc.d, "solid", "cube");
  const int arc = doc_add(*doc.d, "shape", "arc");
  const int cog = doc_add(*doc.d, "shape", "cog");
  ASSERT_GT(cube, 0);
  ASSERT_GT(arc, 0);
  ASSERT_GT(cog, 0);
  EXPECT_EQ(doc_word(*doc.d, cube, "space"), "3d");
  EXPECT_EQ(doc_word(*doc.d, arc, "space"), "2.5d");

  // 2. Shape defaults in doc_usual_on match evaluate_shape SSOT (arc 270, cog 12/0.2).
  EXPECT_NEAR(doc_usual_on(*doc.d, arc, "points"), 270.0, 1e-6);
  EXPECT_NEAR(doc_usual_on(*doc.d, cog, "points"), 12.0, 1e-6);
  EXPECT_NEAR(doc_usual_on(*doc.d, cog, "inner"), 0.2, 1e-6);

  // 3. Explicit shading="unlit" opts a layer out of scene lighting and keeps Surface card visible;
  // hidden lights do not light.
  const int light = doc_add(*doc.d, "light", "point");
  ASSERT_GT(light, 0);
  EXPECT_TRUE(doc_lit(*doc.d, arc));
  EXPECT_NE(doc_words(*doc.d, arc, "shading").find("unlit"), std::string::npos);
  ASSERT_TRUE(doc_say(*doc.d, arc, "shading", "unlit"));
  EXPECT_FALSE(doc_lit(*doc.d, arc));
  EXPECT_NE(doc_cards_of(*doc.d, arc).find("Surface:"), std::string::npos);
  EXPECT_NE(doc_cards_of(*doc.d, arc).find("shading"), std::string::npos);
  ASSERT_TRUE(doc_set(*doc.d, light, "visible", 0.0));
  EXPECT_FALSE(doc_lit(*doc.d, cog));

  // 4. Keying scale_z = 0 or extruding scale_z = 0.05 on a flat extrudable parent
  // preserves 3D child Z position (no 1000x collapse or 0->eps child pop).
  ASSERT_TRUE(doc_set(*doc.d, cube, "parent", (double)cog));
  ASSERT_TRUE(doc_set(*doc.d, cube, "z", 2.0));
  const double zUnset =
      (doc_place(*doc.d, cube, 0.0) * filament::math::double4{0, 0, 0, 1}).z;
  ASSERT_TRUE(doc_key(*doc.d, cog, "scale_z", 0.0, 0.0));
  const double zKeyZero =
      (doc_place(*doc.d, cube, 0.0) * filament::math::double4{0, 0, 0, 1}).z;
  EXPECT_NEAR(zKeyZero, zUnset, 1e-4);
  ASSERT_TRUE(doc_set(*doc.d, cog, "scale_z", 0.05));
  const double zExtruded =
      (doc_place(*doc.d, cube, 0.0) * filament::math::double4{0, 0, 0, 1}).z;
  EXPECT_NEAR(zExtruded, zUnset, 1e-4);

  // 5. Boxcam perspective stays continuous down to 0.2% (no 0.5% ortho snap in view or world frame),
  // and tiny perspective keeps far plane bounded against 24-bit depth exhaustion.
  const int cam = doc_add(*doc.d, "camera", "");
  ASSERT_GT(cam, 0);
  ASSERT_TRUE(doc_set(*doc.d, cam, "perspective", 0.2));
  EXPECT_FALSE(doc_view_camera_of(*doc.d, cam, 0.0).ortho);
  EXPECT_FALSE(doc_camera_frame_world(*doc.d, cam, 0.0).ortho);
  ASSERT_TRUE(doc_set(*doc.d, cam, "perspective", 0.001));
  const auto tinyCam = doc_view_camera_of(*doc.d, cam, 0.0);
  EXPECT_FALSE(tinyCam.ortho);
  EXPECT_LT(tinyCam.far, 200000.0);
  ASSERT_TRUE(doc_set(*doc.d, cam, "perspective", 0.0));
  EXPECT_TRUE(doc_view_camera_of(*doc.d, cam, 0.0).ortho);
  EXPECT_TRUE(doc_camera_frame_world(*doc.d, cam, 0.0).ortho);

  doc.d->stage = nullptr;
}

TEST(Cards, GroupEachDelayAndFromStagger) {
  Layer doc("shape");
  doc.Say("shape", "null", 1);
  doc.Say("group_apply", "each", 1);

  // Three child layers keyed linearly from x = 0 at t = 0 to x = 10 at t = 1.
  for (int i = 0; i < 3; ++i) {
    const int id = 2 + i;
    doc.Say("kind", "shape", id);
    doc.Say("shape", "rect", id);
    ASSERT_TRUE(doc_set(*doc.d, id, "parent", 1.0));
    ASSERT_TRUE(doc_key(*doc.d, id, "x", 0.0, 0.0));
    ASSERT_TRUE(doc_key(*doc.d, id, "x", 1.0, 10.0));
  }

  // Group card exposes Delay / Timing / From properties.
  const std::string cards = doc_cards_of(*doc.d, 1);
  EXPECT_NE(cards.find("stagger"), std::string::npos);
  EXPECT_NE(cards.find("stagger_mode"), std::string::npos);
  EXPECT_NE(cards.find("stagger_from"), std::string::npos);

  // Invariant: stagger = 0 matches untouched member evaluation identically.
  EXPECT_NEAR(doc_number(*doc.d, 2, "x", 0.5, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*doc.d, 3, "x", 0.5, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*doc.d, 4, "x", 0.5, 0.0), 5.0, 1e-6);

  // Step mode from Start: member delays are 0.0s, 0.1s, 0.2s.
  ASSERT_TRUE(doc_set(*doc.d, 1, "stagger", 0.1));
  ASSERT_TRUE(doc_say(*doc.d, 1, "stagger_mode", "step"));
  ASSERT_TRUE(doc_say(*doc.d, 1, "stagger_from", "start"));
  EXPECT_NEAR(doc_number(*doc.d, 2, "x", 0.5, 0.0), 5.0, 1e-5);
  EXPECT_NEAR(doc_number(*doc.d, 3, "x", 0.5, 0.0), 4.0, 1e-5);
  EXPECT_NEAR(doc_number(*doc.d, 4, "x", 0.5, 0.0), 3.0, 1e-5);

  // Edges mode: outer members (0, 2) lead (0.0s delay), middle lags (0.1s).
  ASSERT_TRUE(doc_say(*doc.d, 1, "stagger_from", "edges"));
  EXPECT_NEAR(doc_number(*doc.d, 2, "x", 0.5, 0.0), 5.0, 1e-5);
  EXPECT_NEAR(doc_number(*doc.d, 3, "x", 0.5, 0.0), 4.0, 1e-5);
  EXPECT_NEAR(doc_number(*doc.d, 4, "x", 0.5, 0.0), 5.0, 1e-5);

  // Group's own keyed Each transform also receives the per-member delay.
  ASSERT_TRUE(doc_key(*doc.d, 1, "y", 0.0, 0.0));
  ASSERT_TRUE(doc_key(*doc.d, 1, "y", 1.0, 2.0));
  ASSERT_TRUE(doc_say(*doc.d, 1, "stagger_from", "start"));
  const auto p0 = doc_place(*doc.d, 2, 0.5);
  const auto p1 = doc_place(*doc.d, 3, 0.5);
  const auto p2 = doc_place(*doc.d, 4, 0.5);
  EXPECT_NEAR(p0[3].y, 1.0, 1e-5);
  EXPECT_NEAR(p1[3].y, 0.8, 1e-5);
  EXPECT_NEAR(p2[3].y, 0.6, 1e-5);

  // Returning stagger to 0 restores original synchronized values cleanly.
  ASSERT_TRUE(doc_set(*doc.d, 1, "stagger", 0.0));
  EXPECT_NEAR(doc_number(*doc.d, 2, "x", 0.5, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*doc.d, 3, "x", 0.5, 0.0), 5.0, 1e-6);
  EXPECT_NEAR(doc_number(*doc.d, 4, "x", 0.5, 0.0), 5.0, 1e-6);
}

TEST(Cards, SignalsEaseOvershootAndOneFramePulse) {
  Layer doc("shape");
  ASSERT_TRUE(doc_set(*doc.d, 0, "frame_rate", 60.0));
  ASSERT_TRUE(doc_set(*doc.d, 1, "scale_x", 1.0));
  ASSERT_TRUE(doc_set(*doc.d, 1, "opacity", 0.0));

  // 1. ease=outBack overshoots past [0, 1] without clamping (wave saw: u = t).
  ASSERT_TRUE(doc_say(*doc.d, 1, "signals",
                      "scale_x + 0 1 wave saw 1 0 0 ease=outBack\n"
                      "opacity = 0 1 wave saw 1 0 0 pulse=0.5"));
  // At t = 0.6, Overshoot(0.6) > 1.08 -> scale_x = 1.0 + (> 1.08) > 2.05.
  const double easedAtMid = doc_number(*doc.d, 1, "scale_x", 0.6, 1.0);
  EXPECT_GT(easedAtMid, 2.05);
  // At t = 0.0 (u = 0), Overshoot(0) == 0 -> exact base 1.0.
  EXPECT_NEAR(doc_number(*doc.d, 1, "scale_x", 0.0, 1.0), 1.0, 1e-5);

  // 2. 1-frame rising-edge pulse fires only on the frame crossing 0.5.
  EXPECT_NEAR(doc_number(*doc.d, 1, "opacity", 0.48, 0.0), 0.0, 1e-6);
  EXPECT_NEAR(doc_number(*doc.d, 1, "opacity", 0.505, 0.0), 1.0, 1e-6);
  EXPECT_NEAR(doc_number(*doc.d, 1, "opacity", 0.53, 0.0), 0.0, 1e-6);

  // 3. Canonical signal schema lists stay populated from signals_eval.cpp.
  const auto sources = doc_signal_schema_sources();
  const auto easings = doc_signal_schema_easings();
  EXPECT_FALSE(sources.empty());
  EXPECT_FALSE(easings.empty());
}

}  // namespace
}  // namespace motolii
