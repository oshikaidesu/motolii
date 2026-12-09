// Verifies Layer-1 pure-structure parameter weighting across AviUtl, ISF, WGSL,
// and TileReview.weighed() 4-tier priority (explicit @weight > empirical cache >
// reviewed JSON > Layer-1 static analysis).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/engine_paths.dart' show motoliiShelves;
import 'package:motolii/storage/shelf/empirical_weights_store.dart';
import 'package:motolii/workspace/state/extensions/tiles/param_weight_analyzer.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_review.dart';

void main() {
  group('ParamWeightAnalyzer (Layer 1 pure-structure)', () {
    test(
      'AviUtl Lua dataflow, groups, color aliases, and non-creative zeroing',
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
        expect(w['strength'], greaterThanOrEqualTo(8.0));
        expect(w['extra_shift']!, lessThan(w['strength']!));
        expect(w['debug'], 0.0);
        expect(w['unused_param'], 0.0);
        expect(w['tint_x'], isNotNull);
        expect(w['tint_x'], equals(w['tint_y']));
        expect(w['tint_x'], equals(w['tint_z']));
        expect(w['tint_x'], greaterThan(0.0));
      },
    );

    test('penalizes pure linear coordinate shifts relative to non-linear effect drivers (zero dictionary)', () {
      const src = '''
/*{
  "INPUTS": [
    {"NAME": "inputImage", "TYPE": "image"},
    {"NAME": "paramA", "TYPE": "float", "MIN": -1.0, "MAX": 1.0, "DEFAULT": 0.0},
    {"NAME": "paramB", "TYPE": "float", "MIN": 0.0, "MAX": 1.0, "DEFAULT": 0.0}
  ]
}*/
void main() {
  vec2 uv = isf_FragNormCoord;
  if (paramB <= 0.0) return;
  vec2 shifted = uv + vec2(paramA, 0.0);
  vec2 warped = shifted + vec2(sin(shifted.y * 12.0) * paramB, cos(shifted.x * 12.0) * paramB);
  gl_FragColor = mix(IMG_NORM_PIXEL(inputImage, shifted), IMG_NORM_PIXEL(inputImage, warped), paramB);
}
''';
      final w = ParamWeightAnalyzer.analyzeSource(src, extension: '.fs');
      expect(w['inputImage'], 0.0);
      // Even though paramA is declared first, paramB drives early-return +
      // non-linear trig/mix while paramA is only a linear uv shift.
      expect(w['paramB']!, greaterThan(w['paramA']!));
    });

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
        expect(w['blockSize'], greaterThanOrEqualTo(4.0));
        expect(w['blockSize']!, greaterThan(w['seed']!));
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

    test('scoreMetadata provides unified structural weights for source-less binary plugins', () {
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
      ], title: 'Directional Blur');
      expect(w['blur_radius'], greaterThanOrEqualTo(8.0));
      expect(w['intensity']!, greaterThan(w['quality_mode']!));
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
    });

    test('pure structural analysis ranks key levers on real WGSL/AviUtl files', () {
      final box = ParamWeightAnalyzer.analyzeFile(
        '$motoliiShelves/effects/geometry/am_box.wgsl',
      );
      expect(box['rotX'], greaterThanOrEqualTo(8.0));
      expect(box['rotY'], greaterThanOrEqualTo(6.0));

      final blockDissolve = ParamWeightAnalyzer.analyzeFile(
        '$motoliiShelves/effects/generate/am_blockdissolve.wgsl',
      );
      expect(blockDissolve['strength'], greaterThanOrEqualTo(8.0));
      expect(blockDissolve['blockSize'], greaterThanOrEqualTo(6.0));

      final echo = ParamWeightAnalyzer.analyzeFile(
        '$motoliiShelves/aviutl_scripts/HexBrowns__色付き残像_画像履歴_/Script/色付き残像(画像履歴).anm2',
      );
      expect(echo['count'], greaterThanOrEqualTo(8.0));
      expect(echo['blur'], greaterThanOrEqualTo(6.0));
    });
  });

  group('TileReview.weighed 4-tier integration', () {
    late Directory tmpCache;

    setUp(() {
      tmpCache = Directory.systemTemp.createTempSync('motolii_review_test_');
      EmpiricalWeightsStore.cacheDirOverride = tmpCache.path;
      EmpiricalWeightsStore.invalidate();
      ParamWeightAnalyzer.clearCache();
    });

    tearDown(() {
      EmpiricalWeightsStore.cacheDirOverride = null;
      EmpiricalWeightsStore.invalidate();
      try {
        tmpCache.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('preserves reviewed positive JSON weights and mirrors _r/_g/_b to _x/_y/_z', () {
      final dither = TileReview.weighed(
        motoliiShelves,
        '$motoliiShelves/aviutl_scripts/CatWithNeko__Dither/Dither.anm2',
      );
      expect(dither['js_Dither_str'], 7.0);
      expect(dither['js_Dither_ca_x'], 4.0);
      expect(dither['js_Dither_ca_y'], 4.0);
      expect(dither['js_Dither_ca_z'], 4.0);
    });

    test('falls back to Layer-1 static analysis on unreviewed/all-zero .mod2 entries', () {
      final jpeg = TileReview.weighed(
        motoliiShelves,
        '$motoliiShelves/aviutl_scripts/しけもち__JPEGCrush/JPEGCrush.anm2',
      );
      expect(jpeg['js_JPEGCrush_jpeg_quality'], greaterThanOrEqualTo(8.0));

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

      final pixelSorter = TileReview.weighed(
        motoliiShelves,
        '$motoliiShelves/aviutl_scripts/korarei__PixelSorter_K/PixelSorter_K/PixelSorter_K.anm2',
      );
      expect(pixelSorter['js_PixelSorter_K_track0'], greaterThanOrEqualTo(8.0));
      expect(pixelSorter['js_PixelSorter_K_check0'], lessThan(4.0));
    });

    test('enforces priority: explicit @weight > Layer-2 empirical cache > Layer-1 static', () {
      final script = File('${tmpCache.path}/custom_fx.wgsl')
        ..writeAsStringSync('''
struct Knobs {
  @range(0, 1, 0.01, 0.5) @weight(9.0) pinned: f32,
  @range(0, 1, 0.01, 0.5) alphaKnob: f32,
  @range(0, 1, 0.01, 0.5) betaKnob: f32,
};
@group(0) @binding(2) var<uniform> u : Knobs;
fn main() -> vec4<f32> {
  return vec4<f32>(u.pinned, u.alphaKnob, u.betaKnob, 1.0);
}
''');
      // Before Layer-2 cache: Layer-1 + explicit @weight(9.0).
      final before = TileReview.weighed('', script.path);
      expect(before['js_custom_fx_pinned'], 9.0);

      // Save Layer-2 empirical cache trying to overwrite pinned and boost betaKnob.
      expect(
        EmpiricalWeightsStore.saveProfile(
          script.path,
          const EmpiricalEffectProfile(
            weights: {'pinned': 2.0, 'alphaKnob': 3.5, 'betaKnob': 8.8},
          ),
        ),
        isTrue,
      );
      final after = TileReview.weighed('', script.path);
      // Explicit @weight(9.0) ALWAYS wins over empirical cache.
      expect(after['js_custom_fx_pinned'], 9.0);
      // Empirical cache overrides Layer-1 static order.
      expect(after['js_custom_fx_betaKnob'], 8.8);
      expect(after['js_custom_fx_alphaKnob'], 3.5);
    });
  });
}
