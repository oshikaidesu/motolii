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

    test('honors explicit @weight(N) annotations in WGSL structs', () {
      const src = '''
struct Knobs {
  @range(0, 1, 0.01, 0.5) @weight(9.0) hero: f32,
  @range(0, 1, 0.01, 0.5) @weight(2.0) subtle: f32,
};
@group(0) @binding(2) var<uniform> _uniform0 : Knobs;
fn _skslMain(_stageIn: FSIn, _stageOut: ptr<function, FSOut>) {
  (*_stageOut).sk_FragColor = vec4<f32>(_uniform0.hero + _uniform0.subtle);
}
''';
      final w = ParamWeightAnalyzer.analyzeSource(src, extension: '.wgsl');
      expect(w['hero'], 9.0);
      expect(w['subtle'], 2.0);
    });

    test('bridges Lua pixelshader constant slots to HLSL cbuffer fields and early-return guards', () {
      const src = '''
--track0:Threshold,0,255,32
--track1:Aux,0,10,1
--[[pixelshader@ps_main:
cbuffer params : register(b0) {
  float cut;
  float aux_v;
};
float4 ps_main(float4 pos : SV_Position, float2 uv : TEXCOORD0) : SV_Target {
  float4 c = src.Sample(smp, uv + float2(cut, 0.0));
  return mix(c, float4(1,1,1,1), cut);
}
]]
if obj.track0 <= 0 then return end
local v0 = obj.track0 / 255.0
local v1 = obj.track1
obj.pixelshader("ps_main", "object", "object", { v0, v1 })
''';
      final w = ParamWeightAnalyzer.analyzeSource(src, extension: '.anm2');
      expect(w['track0'], greaterThanOrEqualTo(8.0));
      expect(w['track0']!, greaterThan(w['track1']!));
    });

    test(
      'scoreMetadata provides unified weights for source-less binary plugins',
      () {
        final w = ParamWeightAnalyzer.scoreMetadata(const [
          ParamMeta(name: 'blur_radius', label: 'Blur Radius', high: 100),
          ParamMeta(name: 'intensity', label: 'Intensity', high: 100),
          ParamMeta(
            name: 'quality_mode',
            label: 'Quality Mode',
            kind: ParamMetaKind.select,
            folded: true,
            group: 'Advanced',
            choiceCount: 3,
          ),
          ParamMeta(
            name: 'debug_overlay',
            label: 'デバッグ表示',
            kind: ParamMetaKind.check,
            folded: true,
            group: 'Debug',
          ),
        ]);
        expect(w['blur_radius'], greaterThanOrEqualTo(8.0));
        expect(w['intensity'], greaterThanOrEqualTo(6.0));
        expect(w['quality_mode']!, lessThan(4.0));
        expect(w['debug_overlay'], 0.0);
        expect(ParamWeightAnalyzer.isRepresentativeName('Blur Radius'), isTrue);
        expect(
          ParamWeightAnalyzer.isRepresentativeName('resize_height'),
          isFalse,
        );
        expect(
          ParamWeightAnalyzer.isRepresentativeName('rowGlitchSeed'),
          isFalse,
        );
        expect(ParamWeightAnalyzer.isRepresentativeName('glitchScale'), isTrue);
      },
    );

    test('aligns with --about showcase callouts, camelCase seeds, and effect titles across WGSL/ISF', () {
      final glowScan = ParamWeightAnalyzer.analyzeFile(
        '$motoliiShelves/effects/stylize/am_glowscan.wgsl',
      );
      expect(glowScan['R_position'], greaterThanOrEqualTo(8.0));

      final box = ParamWeightAnalyzer.analyzeFile(
        '$motoliiShelves/effects/geometry/am_box.wgsl',
      );
      expect(box['rotX'], greaterThanOrEqualTo(8.0));
      expect(box['rotY'], greaterThanOrEqualTo(8.0));

      final electric = ParamWeightAnalyzer.analyzeFile(
        '$motoliiShelves/effects/stylize/am_electricedges.wgsl',
      );
      expect(electric['evolution'], greaterThanOrEqualTo(8.0));

      final echo = ParamWeightAnalyzer.analyzeFile(
        '$motoliiShelves/aviutl_scripts/HexBrowns__色付き残像_画像履歴_/Script/色付き残像(画像履歴).anm2',
      );
      expect(echo['count'], greaterThanOrEqualTo(8.0));
      expect(echo['col1_x'], greaterThanOrEqualTo(4.0));
    });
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
      expect(pixelSorter['js_PixelSorter_K_track0'], greaterThanOrEqualTo(6.0));
      expect(pixelSorter['js_PixelSorter_K_s0'], greaterThanOrEqualTo(4.0));
      expect(pixelSorter['js_PixelSorter_K_check0'], lessThan(4.0));
    });
  });
}
