import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show parsePanelOpsJson;
import 'package:motolii/workspace/state/svg_to_motolii_ops.dart';

void main() {
  const stageW = 5.716;
  const stageH = 3.215;

  test('compiles 1920x1080 SVG groups, transforms, shapes, and text into native Motolii ops', () {
    const svg = '''
<svg viewBox="0 0 1920 1080" xmlns="http://www.w3.org/2000/svg">
  <style>
    .muted { fill: #5e6470; font-family: SFNSMono, monospace; }
  </style>
  <g id="Backdrop" data-place="back">
    <text id="Ghost" x="960" y="540" dominant-baseline="central" text-anchor="middle"
          font-family="DIN Condensed Bold" font-size="480" letter-spacing="-0.025em"
          fill="#d8dde6" data-slide-x="-0.3@0.0..0.6">EUDYPTULA</text>
  </g>
  <g id="Ornament" data-place="front" transform="translate(100, 50)">
    <rect id="TagBar" x="0" y="0" width="200" height="40" fill="#161922"/>
    <line id="Rule" x1="0" y1="100" x2="400" y2="100" stroke="#d91e2a" stroke-width="2"
          data-trim="0.15..0.60"/>
    <circle id="Dot" cx="50" cy="50" r="10" fill="#d91e2a"/>
    <text id="Quote" x="0" y="200" font-family="NewYorkItalic, serif" font-style="italic"
          font-size="24" fill="#222222" data-fade="0.2..0.6">
      <tspan x="0" y="200">In diving, its little wings</tspan>
      <tspan x="0" dy="32">are used as fins.</tspan>
    </text>
    <text id="CJK" x="1700" y="300" writing-mode="vertical-rl" font-size="48" fill="#111111">コガタペンギン</text>
    <text id="Spec" class="muted" x="1700" y="960" text-anchor="end" font-size="14">U+1F427</text>
  </g>
</svg>
''';

    final res = compileSvgToPanelOps(
      svg,
      stageWidth: stageW,
      stageHeight: stageH,
    );
    expect(res.errors, isEmpty);
    expect(res.ops, hasLength(2));

    final back = res.ops[0];
    expect(back.op, 'group');
    expect(back.name, 'Backdrop');
    expect(back.place, 'back');
    expect(back.children, hasLength(1));
    final ghost = back.children.first;
    expect(ghost.kind, 'text');
    expect(ghost.file, 'DIN Condensed Bold');
    expect(ghost.sayMap['text'], 'EUDYPTULA');
    expect(ghost.sayMap['align'], 'center');
    expect(ghost.setMap['x'], closeTo(0.0, 0.01));
    expect(ghost.setMap['y'], closeTo(0.0, 0.01));
    expect(ghost.setMap['letter_spacing'], closeTo(-25.0, 0.1));
    expect(ghost.keys.map((k) => k.name), ['x', 'x']);

    final front = res.ops[1];
    expect(front.op, 'group');
    expect(front.name, 'Ornament');
    expect(front.place, 'front');
    expect(front.children, hasLength(6));

    final tagBar = front.children[0];
    expect(tagBar.kind, 'shape');
    expect(tagBar.file, 'path');
    expect(tagBar.sayMap['fill'], '#161922');
    expect(tagBar.sayMap['path'], startsWith('M '));

    final rule = front.children[1];
    expect(rule.kind, 'shape');
    expect(rule.file, 'path');
    expect(rule.sayMap['fill'], 'none');
    expect(rule.sayMap['stroke'], '#d91e2a');
    expect(rule.setMap['stroke_width'], closeTo(2.0, 0.05));
    expect(rule.keys.map((k) => (k.name, k.value)), [
      ('trim', 1.0),
      ('trim', 0.0),
    ]);

    final quote = front.children[3];
    expect(quote.kind, 'text');
    expect(quote.file, 'NewYorkItalic');
    expect(
      quote.sayMap['text'],
      'In diving, its little wings\nare used as fins.',
    );
    expect(quote.keys.map((k) => k.name), ['opacity', 'opacity']);

    final cjk = front.children[4];
    expect(cjk.kind, 'text');
    expect(cjk.file, 'Arial Unicode');
    expect(cjk.sayMap['writing'], 'vertical');

    final spec = front.children[5];
    expect(spec.kind, 'text');
    expect(spec.file, 'SFNSMono');
    expect(spec.sayMap['fill'], '#5e6470');
    expect(spec.sayMap['align'], 'right');
    expect(spec.setMap['anchor_x'], 1.0);
  });

  test('parsePanelOpsJson parses import_svg op cleanly', () {
    final parsed = parsePanelOpsJson(
      '{"ops":[{"svg":"<svg viewBox=\\"0 0 100 100\\"><rect x=\\"10\\" y=\\"10\\" width=\\"20\\" height=\\"20\\" fill=\\"#111\\"/></svg>","place":"front"}]}',
    );
    expect(parsed.error, isNull);
    expect(parsed.ops, hasLength(1));
    expect(parsed.ops.first.op, 'import_svg');
    expect(parsed.ops.first.svg, contains('<rect'));
    expect(parsed.ops.first.place, 'front');
  });

  test('rejects invalid or empty SVG cleanly', () {
    final bad = compileSvgToPanelOps(
      '<div>not svg</div>',
      stageWidth: stageW,
      stageHeight: stageH,
    );
    expect(bad.errors, isNotEmpty);
    expect(bad.ops, isEmpty);
  });
}
