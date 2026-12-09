// An effect's values reach the Inspector named with the ID of its one use; their weights must still be found.
import 'package:motolii/workspace/state/inspector/inspector_reads.dart'
    show isEndImageParam;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/engine_paths.dart' show motoliiShelves;
import 'package:motolii/workspace/inspector_feed/cards.dart'
    show autoHeroLimit, splitCardParams, weightOf;
import 'package:motolii/workspace/state/extensions/tiles/tile_review.dart';

void main() {
  final weights = TileReview.weighed(
    motoliiShelves,
    '$motoliiShelves/effects/glitch/Bad TV.fs',
  );

  test('a value named with the use ID finds its weight', () {
    // app/assets/effect_parameter_weights.json gives Bad TV's distortion1 an 8.
    expect(weightOf(weights, 'a1b2c3:js_Bad_TV_distortion1'), 8);
  });

  test('a value named without one still finds it', () {
    expect(weightOf(weights, 'js_Bad_TV_distortion1'), 8);
  });

  test('a value that was not weighed has none', () {
    expect(weightOf(weights, 'a1b2c3:js_Bad_TV_nothing'), isNull);
  });

  test('splitCardParams folds ungrouped script cards over autoHeroLimit', () {
    final plain = ['js_a', 'js_b', 'js_radius', 'js_c', 'js_speed', 'js_d'];
    final (heroes, adv) = splitCardParams(
      title: 'Custom Script',
      plain: plain,
      hasExplicitFolds: false,
      weights: {'js_d': 9, 'js_a': 2},
    );
    expect(heroes.length, autoHeroLimit);
    // Weighted top params and representative names win while keeping file order.
    expect(heroes, containsAll(['js_d', 'js_a', 'js_radius', 'js_speed']));
    expect(adv, ['js_b', 'js_c']);
  });

  test(
    'splitCardParams leaves explicit folds and built-in host cards intact',
    () {
      final plain = ['js_1', 'js_2', 'js_3', 'js_4', 'js_5', 'js_6'];
      final (h1, a1) = splitCardParams(
        title: 'Grouped Script',
        plain: plain,
        hasExplicitFolds: true,
        weights: const {},
      );
      expect(h1, plain);
      expect(a1, isEmpty);

      final (h2, a2) = splitCardParams(
        title: 'Transform',
        plain: plain,
        hasExplicitFolds: false,
        weights: const {},
      );
      expect(h2, plain);
      expect(a2, isEmpty);
    },
  );

  test(
    'isEndImageParam matches transition endImage inputs with or without ID',
    () {
      expect(isEndImageParam('endImage'), isTrue);
      expect(isEndImageParam('js_CrossZoom_endImage'), isTrue);
      expect(isEndImageParam('a1b2c3:js_CrossZoom_endImage'), isTrue);
      expect(isEndImageParam('a1b2c3:effect_mask_layer'), isFalse);
    },
  );
}
