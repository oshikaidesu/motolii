// Verifies static code analysis parameter weighting across AviUtl, ISF, WGSL,
// and TileReview.weighed() fallback/color-alias behavior.
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/engine_paths.dart' show motoliiShelves;
import 'package:motolii/workspace/inspector_feed/param_weight_analyzer.dart';
import 'package:motolii/workspace/shelf/effect_tiles_review.dart';

void main() {
  group('ParamWeightAnalyzer', () {
    test(
      'AviUtl Lua dataflow, groups, gating, color aliases, and debug zeroing',
      () {
        const src = '''
--track@strength:強さ,0,100,50,1
--group:詳細,false
--check@use_extra:追加を有効,0
--track@extra_shift:追加シフト,0,100,10,1
--color@tint:色,0xff8800
--check@debug:デバッグ,0
--track@unused_param:未使用,0,10,5,1
local amt = strength * 0.01
obj.zoom = obj.zoom * (1 + amt)
obj.ox = obj.ox + amt * 20
local r, g, b = RGB(tint)
obj.effect("単色化", "color", tint)
if use_extra ~= 0 then
  obj.oy = obj.oy + extra_shift
end
if debug ~= 0 then
  print("dbg")
end
''';
        final w = ParamWeightAnalyzer.analyzeSource(src, extension: '.anm2');
        // Flagship param driving obj.zoom/ox hits 浅黄 (>= 8).
        expect(w['strength'], greaterThanOrEqualTo(8.0));
        // Gated/folded secondary param scores well below flagship.
        expect(w['extra_shift']!, lessThan(w['strength']!));
        // Debug and unused params stay 0.
        expect(w['debug'], 0.0);
        expect(w['unused_param'], 0.0);
        // Color emits matching _x/_y/_z (and _r/_g/_b) weights for Flutter color picker.
        expect(w['tint_x'], isNotNull);
        expect(w['tint_x'], equals(w['tint_y']));
        expect(w['tint_x'], equals(w['tint_z']));
        expect(w['tint_x'], greaterThan(0.0));
      },
    );

    test(
      'ISF GLSL shader ranks UV/output driver above seed and unused inputs',
      () {
        const src = '''
/*{
  "INPUTS": [
    {"NAME": "inputImage", "TYPE": "image"},
    {"NAME": "amount", "TYPE": "float", "MIN": 0.0, "MAX": 1.0, "DEFAULT": 0.5},
    {"NAME": "seed", "TYPE": "float", "MIN": 0.0, "MAX": 100.0, "DEFAULT": 1.0},
    {"NAME": "deadKnob", "TYPE": "float", "MIN": 0.0, "MAX": 1.0, "DEFAULT": 0.0}
  ]
}*/
void main() {
  vec2 uv = isf_FragNormCoord;
  vec2 warped = uv + vec2(sin(uv.y * 10.0 + seed) * amount * 0.1, 0.0);
  vec4 c = IMG_NORM_PIXEL(inputImage, warped);
  gl_FragColor = mix(IMG_NORM_PIXEL(inputImage, uv), c, amount);
}
''';
        final w = ParamWeightAnalyzer.analyzeSource(src, extension: '.fs');
        expect(w['inputImage'], 0.0);
        expect(w['deadKnob'], 0.0);
        expect(w['amount'], greaterThanOrEqualTo(8.0));
        expect(w['seed']!, lessThan(w['amount']!));
      },
    );

    test(
      'WGSL struct Knobs parses @range/@label/@advanced/@auto annotations',
      () {
        const src = '''
struct Knobs {
  @auto resolution: vec2<f32>,
  @auto time: f32,
  @range(0, 1, 0.001, 0.75) strength: f32,
  @label("Size")
  @range(1, 500, 0.1, 10) blockSize: f32,
  @advanced
  @range(0, 5, 0.01, 0) seed: f32,
  layerRect: vec4<f32>,
};
@group(0) @binding(2) var<uniform> _uniform0 : Knobs;
fn _skslMain(_stageIn: FSIn, _stageOut: ptr<function, FSOut>) {
  let d = floor(_stageIn.sk_FragCoord.xy / _uniform0.blockSize) + _uniform0.seed;
  let k = step(_uniform0.strength, fract(d.x * 0.13));
  (*_stageOut).sk_FragColor = textureSample(t, s, d) * k;
}
''';
        final w = ParamWeightAnalyzer.analyzeSource(src, extension: '.wgsl');
        expect(w.containsKey('resolution'), isFalse);
        expect(w.containsKey('layerRect'), isFalse);
        expect(w['strength'], greaterThanOrEqualTo(8.0));
        expect(w['blockSize'], greaterThanOrEqualTo(6.0));
        expect(w['seed']!, lessThan(w['strength']!));
      },
    );
  });

  group('TileReview.weighed integration', () {
    test('preserves reviewed positive JSON weights and mirrors _r/_g/_b to _x/_y/_z', () {
      // CatWithNeko Dither has reviewed weights including ca_r/ca_g/ca_b: 4.
      final dither = TileReview.weighed(
        motoliiShelves,
        '$motoliiShelves/aviutl_scripts/CatWithNeko__Dither/Dither.anm2',
      );
      expect(dither['js_Dither_str'], 7.0);
      expect(dither['js_Dither_ca_x'], 4.0);
      expect(dither['js_Dither_ca_y'], 4.0);
      expect(dither['js_Dither_ca_z'], 4.0);
    });

    test('automatically falls back to static analysis on all-zero stale .mod2 entries', () {
      final jpeg = TileReview.weighed(
        motoliiShelves,
        '$motoliiShelves/aviutl_scripts/しけもち__JPEGCrush/JPEGCrush.anm2',
      );
      expect(jpeg['js_JPEGCrush_jpeg_quality'], greaterThanOrEqualTo(8.0));
      expect(
        jpeg['js_JPEGCrush_binary_glitch_count'],
        greaterThanOrEqualTo(6.0),
      );

      final tsc = TileReview.weighed(
        motoliiShelves,
        '$motoliiShelves/aviutl_scripts/sevenc-nanashi__transform_specific_chars.anm2/Script/transform_specific_chars.anm2.anm2',
      );
      expect(
        tsc['js_transform_specific_chars_anm2_target_chars'],
        greaterThanOrEqualTo(8.0),
      );
      expect(tsc['js_transform_specific_chars_anm2_debug'], 0.0);
      expect(tsc['js_transform_specific_chars_anm2_terminate'], 0.0);
      expect(tsc['js_transform_specific_chars_anm2_color_x'], greaterThan(0.0));

      final pixelSorter = TileReview.weighed(
        motoliiShelves,
        '$motoliiShelves/aviutl_scripts/korarei__PixelSorter_K/PixelSorter_K/PixelSorter_K.anm2',
      );
      expect(pixelSorter['js_PixelSorter_K_track2'], greaterThanOrEqualTo(8.0));
      expect(pixelSorter['js_PixelSorter_K_s0'], greaterThanOrEqualTo(6.0));
      expect(pixelSorter['js_PixelSorter_K_check0'], lessThan(4.0));
    });
  });
}
