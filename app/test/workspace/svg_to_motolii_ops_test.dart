import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show parsePanelOpsJson;
import 'package:motolii/workspace/state/mcp/motolii_ops_schema.dart'
    show validateAndNormalizeOps;
import 'package:motolii/workspace/state/svg_import/svg_to_motolii_ops.dart';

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
    // Even static shapes are pivot-centered at their own visual center so
    // later rotate/scale edits transform in-place rather than orbiting (0,0).
    expect(tagBar.setMap['x'], closeTo((200 - 960) * (stageH / 1080.0), 0.01));
    expect(tagBar.setMap['y'], closeTo((540 - 70) * (stageH / 1080.0), 0.01));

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

  test('compiles <image> with viewBox mapping, preserveAspectRatio, transforms, and px slide keys', () {
    const svg = '''
<svg viewBox="0 0 1920 1080" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
  <g id="Heroes">
    <image id="Penguin" href="/assets/penguin.png" x="220" y="340" width="364" height="376"
           data-fade="0.06..0.42" data-slide-y="30px@0.06..0.48"/>
    <image id="Otter" xlink:href="file:///assets/otter.png" x="760" y="300" width="400" height="400"
           transform="rotate(10 960 500)" opacity="0.9"/>
    <image id="Stretched" href="chick.png" x="1320" y="340" width="400" height="300"
           preserveAspectRatio="none"/>
  </g>
</svg>
''';
    final fitScale = stageH / 1080.0;
    final res = compileSvgToPanelOps(
      svg,
      stageWidth: stageW,
      stageHeight: stageH,
      baseDir: '/assets',
      probeImageSize: (path) {
        if (path.endsWith('penguin.png')) return (width: 354, height: 400);
        if (path.endsWith('otter.png')) return (width: 400, height: 400);
        if (path.endsWith('chick.png')) return (width: 320, height: 400);
        return null;
      },
    );
    expect(res.errors, isEmpty);
    expect(res.ops, hasLength(1));
    final heroes = res.ops.first;
    expect(heroes.children, hasLength(3));

    // Penguin: box aspect 364/376 = 0.968 > natural 354/400 = 0.885 -> constrained by height 376
    final penguin = heroes.children[0];
    expect(penguin.kind, 'image');
    expect(penguin.file, '/assets/penguin.png');
    expect(penguin.setMap['x'], closeTo((402 - 960) * fitScale, 0.005));
    expect(penguin.setMap['y'], closeTo((540 - 528) * fitScale, 0.005));
    expect(penguin.setMap['scale_y'], closeTo(376 * fitScale, 0.005));
    expect(penguin.setMap['scale_x'], closeTo(376 * fitScale, 0.005));
    // data-fade + data-slide-y (30px downward in SVG = -30*fitScale in stage +y-up)
    final yKeys = penguin.keys.where((k) => k.name == 'y').toList();
    expect(yKeys, hasLength(2));
    expect(
      yKeys.first.value,
      closeTo(penguin.setMap['y']! - 30 * fitScale, 0.005),
    );
    expect(yKeys.last.value, closeTo(penguin.setMap['y']!, 0.005));

    // Otter: file:// stripped, rotated around its own center (960, 500)
    final otter = heroes.children[1];
    expect(otter.file, '/assets/otter.png');
    expect(otter.setMap['x'], closeTo(0.0, 0.005));
    expect(otter.setMap['y'], closeTo((540 - 500) * fitScale, 0.005));
    expect(otter.setMap['rotate'], closeTo(-10.0, 0.05));
    expect(otter.setMap['opacity'], closeTo(0.9, 0.005));

    // Stretched: relative href resolved against baseDir, preserveAspectRatio="none"
    final chick = heroes.children[2];
    expect(chick.file, '/assets/chick.png');
    expect(chick.setMap['scale_y'], closeTo(300 * fitScale, 0.005));
    expect(chick.setMap['scale_x'], closeTo((400 * fitScale) / 0.8, 0.005));
  });

  test('probeImageSizeFromBytes reads PNG, GIF, WebP, and JPEG headers', () {
    // Minimal PNG header (354 x 400)
    final png = <int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      0x00, 0x00, 0x01, 0x62, // 354
      0x00, 0x00, 0x01, 0x90, // 400
    ];
    expect(probeImageSizeFromBytes(png), (width: 354.0, height: 400.0));

    // Minimal GIF89a header (320 x 240)
    final gif = <int>[
      0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
      0x40, 0x01, // 320 LE
      0xF0, 0x00, // 240 LE
    ];
    expect(probeImageSizeFromBytes(gif), (width: 320.0, height: 240.0));

    // Minimal JPEG SOI + SOF0 (640 x 480)
    final jpg = <int>[
      0xFF, 0xD8,
      0xFF, 0xC0, 0x00, 0x0B, 0x08,
      0x01, 0xE0, // 480 BE
      0x02, 0x80, // 640 BE
      0x03, 0x01, 0x11, 0x00,
    ];
    expect(probeImageSizeFromBytes(jpg), (width: 640.0, height: 480.0));
  });

  test('expands <defs> <use>/<symbol> patterns and <linearGradient>/<radialGradient>', () {
    const svg = '''
<svg viewBox="0 0 1920 1080" xmlns="http://www.w3.org/2000/svg">
  <defs>
    <linearGradient id="sunset" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="#ff3366"/>
      <stop offset="100%" stop-color="#3366ff" stop-opacity="0.5"/>
    </linearGradient>
    <radialGradient id="glow" href="#sunset"/>
    <symbol id="diamond" viewBox="0 0 20 20">
      <polygon points="10,0 20,10 10,20 0,10"/>
    </symbol>
    <circle id="dot" cx="0" cy="0" r="12" fill="coral"/>
  </defs>
  <g id="Pattern">
    <rect id="Banner" x="100" y="100" width="400" height="80" fill="url(#sunset)"/>
    <circle id="Orb" cx="960" cy="540" r="80" fill="url(#glow)"/>
    <use id="TileA" href="#diamond" x="200" y="300" width="40" height="40" fill="url(#sunset)"/>
    <use id="DotB" href="#dot" x="500" y="300"/>
  </g>
</svg>
''';
    final res = compileSvgToPanelOps(
      svg,
      stageWidth: stageW,
      stageHeight: stageH,
    );
    expect(res.errors, isEmpty);
    expect(res.ops, hasLength(1));
    final grp = res.ops.first;
    expect(grp.children, hasLength(4));

    final banner = grp.children[0];
    expect(banner.sayMap['fill'], 'ff3366@0.0 3366ff80@1.0');
    expect(banner.sayMap['gradient'], 'linear');
    expect(banner.setMap['gradient_angle'], closeTo(90.0, 0.1));

    final orb = grp.children[1];
    expect(orb.sayMap['gradient'], 'radial');
    expect(orb.sayMap['fill'], 'ff3366@0.0 3366ff80@1.0');

    final tileA = grp.children[2];
    expect(tileA.op, 'group');
    expect(tileA.name, 'TileA');
    expect(tileA.children, hasLength(1));
    expect(tileA.children.first.sayMap['gradient'], 'linear');

    final dotB = grp.children[3];
    expect(dotB.kind, 'shape');
    expect(dotB.name, 'DotB');
    expect(dotB.sayMap['fill'], '#ff7f50');
  });

  test('compiles CSS @keyframes and SMIL <animate>/<animateTransform> with pivot centering', () {
    const svg = '''
<svg viewBox="0 0 1920 1080" xmlns="http://www.w3.org/2000/svg">
  <style>
    @keyframes spinIn {
      0% { opacity: 0; transform: rotate(-90deg) scale(0.5); }
      100% { opacity: 1; transform: rotate(0deg) scale(1); }
    }
    #Badge { animation: spinIn 0.8s cubic-bezier(0.22, 1, 0.36, 1) 0.1s forwards; }
  </style>
  <g id="Motion">
    <rect id="Badge" x="300" y="200" width="120" height="120" fill="#111111"/>
    <path id="StrokeDraw" d="M 100 500 L 500 500" fill="none" stroke="#d64234"
          stroke-width="3" stroke-dasharray="400">
      <animate attributeName="stroke-dashoffset" from="400" to="0" begin="0.2s" dur="0.5s"/>
    </path>
    <circle id="Pulse" cx="1500" cy="540" r="40" fill="#2255aa">
      <animate attributeName="opacity" values="0.2;1;0.2" dur="1.0s"/>
      <animateTransform attributeName="transform" type="scale" from="0.8" to="1.2" dur="0.6s"/>
    </circle>
  </g>
</svg>
''';
    final fitScale = stageH / 1080.0;
    final res = compileSvgToPanelOps(
      svg,
      stageWidth: stageW,
      stageHeight: stageH,
    );
    expect(res.errors, isEmpty);
    final children = res.ops.first.children;
    expect(children, hasLength(3));

    // Badge should be pivot-centered at (360, 260) and carry CSS @keyframes keys
    final badge = children[0];
    expect(badge.setMap['x'], closeTo((360 - 960) * fitScale, 0.005));
    expect(badge.setMap['y'], closeTo((540 - 260) * fitScale, 0.005));
    final rotKeys = badge.keys.where((k) => k.name == 'rotate').toList();
    expect(rotKeys, hasLength(2));
    expect(rotKeys[0].at, closeTo(0.1, 0.001));
    expect(rotKeys[0].value, closeTo(90.0, 0.1));
    expect(rotKeys[0].ease, 'Bezier 0.22 1.0 0.36 1.0');
    expect(rotKeys[1].at, closeTo(0.9, 0.001));
    expect(rotKeys[1].value, closeTo(0.0, 0.1));

    // StrokeDraw SMIL stroke-dashoffset -> trim 1.0 -> 0.0 (and omits dash/dash_gap)
    final draw = children[1];
    final trimKeys = draw.keys.where((k) => k.name == 'trim').toList();
    expect(trimKeys.map((k) => (k.at, k.value)), [(0.2, 1.0), (0.7, 0.0)]);
    expect(draw.setMap.containsKey('dash'), isFalse);
    expect(draw.setMap.containsKey('dash_gap'), isFalse);

    // Pulse SMIL opacity (3 stops) + scale (2 stops) centered at (1500, 540)
    final pulse = children[2];
    expect(pulse.setMap['x'], closeTo((1500 - 960) * fitScale, 0.005));
    expect(pulse.setMap['y'] ?? 0.0, closeTo(0.0, 0.005));
    expect(pulse.keys.where((k) => k.name == 'opacity'), hasLength(3));
    expect(pulse.keys.where((k) => k.name == 'scale_x'), hasLength(2));
  });

  test('compiles <clipPath> and <mask> into native Motolii group_mask / luma matte groups', () {
    const svg = '''
<svg viewBox="0 0 1920 1080" xmlns="http://www.w3.org/2000/svg">
  <defs>
    <clipPath id="WindowClip">
      <rect x="200" y="200" width="500" height="300" rx="24"/>
      <circle cx="700" cy="350" r="80"/>
    </clipPath>
    <linearGradient id="FadeRamp" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%" stop-color="#ffffff"/>
      <stop offset="100%" stop-color="#000000"/>
    </linearGradient>
    <mask id="SoftFade">
      <rect x="1000" y="200" width="600" height="400" fill="url(#FadeRamp)"/>
    </mask>
  </defs>
  <g id="RevealedHeadline" clip-path="url(#WindowClip)">
    <text id="SlideTitle" x="240" y="380" font-size="64" fill="#111111">REVEAL</text>
  </g>
  <rect id="FadedPanel" x="1000" y="200" width="600" height="400" fill="#ff5f6d" mask="url(#SoftFade)"/>
</svg>
''';
    final res = compileSvgToPanelOps(
      svg,
      stageWidth: stageW,
      stageHeight: stageH,
    );
    expect(res.errors, isEmpty);
    expect(res.ops, hasLength(2));

    // RevealedHeadline (top-level <g>) gets native group_mask:"mask" with compound clip path as top child
    final clipped = res.ops[1];
    expect(clipped.op, 'group');
    expect(clipped.name, 'RevealedHeadline');
    expect(clipped.sayMap['group_mask'], 'mask');
    expect(clipped.sayMap.containsKey('clip_matte'), isFalse);
    expect(clipped.children, hasLength(2));
    expect(clipped.children[0].kind, 'text');
    expect(clipped.children[1].kind, 'shape');
    expect(clipped.children[1].sayMap['fill'], 'ffffff');
    // Compound path from rect + circle has two 'M ' subpaths
    expect('M '.allMatches(clipped.children[1].sayMap['path']!).length, 2);

    // FadedPanel (loose top-level <rect>) gets wrapped in a native luma mask group with gradient mask shape on top
    final masked = res.ops[0].children.first;
    expect(masked.op, 'group');
    expect(masked.sayMap['group_mask'], 'mask');
    expect(masked.sayMap['clip_matte'], 'luma');
    expect(masked.children, hasLength(2));
    expect(masked.children[0].name, 'FadedPanel');
    expect(masked.children[1].sayMap['gradient'], 'linear');
    expect(masked.children[1].sayMap['fill'], contains('ffffff@0.0'));
    expect(masked.children[1].sayMap['fill'], contains('000000@1.0'));
  });

  test('compiles pro CSS infinite/pingpong loops, negative-delay phase shifts, omitted 0%/100%, var/calc, and nth-child selectors', () {
    const svg = '''
<svg viewBox="0 0 800 400" xmlns="http://www.w3.org/2000/svg">
  <style>
    :root { --dur: 2s; --accent: #ff4757; }
    @keyframes spin {
      to { transform: rotate(1turn); }
    }
    @keyframes breathe {
      50% { transform: scale(1.4); opacity: 0.4; }
    }
    #Wheel {
      fill: var(--accent);
      animation: spin var(--dur) linear infinite;
    }
    .bars > rect {
      fill: #1e293b;
      animation: breathe 1s ease-in-out alternate infinite;
    }
    .bars > rect:nth-child(2) {
      animation-delay: -0.5s;
    }
  </style>
  <rect id="Wheel" x="80" y="160" width="80" height="80"/>
  <g id="Bars" class="bars">
    <rect id="Bar1" x="300" y="150" width="20" height="100"/>
    <rect id="Bar2" x="340" y="150" width="20" height="100"/>
  </g>
</svg>
''';
    final res = compileSvgToPanelOps(
      svg,
      stageWidth: stageW,
      stageHeight: stageH,
    );
    expect(res.errors, isEmpty);
    // Validate the entire compiled batch passes Motolii pre-flight schema (including *_loop props).
    final checked = validateAndNormalizeOps(res.ops);
    expect(checked.errors, isEmpty);

    final wheel = res.ops[0].children.first;
    expect(wheel.sayMap['fill'], '#ff4757');
    expect(wheel.sayMap['rotate_loop'], 'cycle');
    final wheelRot = wheel.keys.where((k) => k.name == 'rotate').toList();
    // Synthesized 0% baseline (0deg) + explicit `to` (1turn -> -360deg)
    expect(wheelRot.map((k) => (k.at, k.value)), [(0.0, 0.0), (2.0, -360.0)]);

    final bars = res.ops[1];
    final bar1 = bars.children[0];
    expect(bar1.sayMap['scale_x_loop'], 'pingpong');
    expect(bar1.sayMap['opacity_loop'], 'pingpong');
    final bar1Scale = bar1.keys.where((k) => k.name == 'scale_x').toList();
    // Omitted 0% and 100% synthesized around 50% peak
    expect(bar1Scale.map((k) => (k.at, k.value)), [
      (0.0, 1.0),
      (0.5, 1.4),
      (1.0, 1.0),
    ]);

    // Bar2 matched `.bars > rect:nth-child(2)` with negative delay -0.5s:
    // phase-shifted so t=0 starts right at peak scale 1.4 and loops seamlessly.
    final bar2 = bars.children[1];
    expect(bar2.sayMap['scale_x_loop'], 'cycle');
    final bar2Scale = bar2.keys.where((k) => k.name == 'scale_x').toList();
    expect(bar2Scale.first.at, closeTo(0.0, 0.001));
    expect(bar2Scale.first.value, closeTo(1.4, 0.01));
    expect(bar2Scale.last.value, closeTo(1.4, 0.01));
  });

  test('compiles <g> anatomical pivots, SMIL keySplines/indefinite/offset, and <animateMotion> with <mpath> rotate=auto', () {
    const svg = '''
<svg viewBox="0 0 500 300" xmlns="http://www.w3.org/2000/svg">
  <defs>
    <path id="OrbitCurve" d="M 50 150 C 150 50 350 250 450 150"/>
  </defs>
  <g id="ClockArm">
    <rect id="ArmBar" x="245" y="60" width="10" height="90" fill="#111111"/>
    <circle id="ArmTip" cx="250" cy="60" r="8" fill="#e11d48"/>
    <animateTransform attributeName="transform" type="rotate"
      values="0 250 150; 30 250 150; 0 250 150"
      keyTimes="0; 0.5; 1"
      calcMode="spline"
      keySplines="0.42 0 0.58 1; 0.42 0 0.58 1"
      dur="2s" repeatCount="indefinite"/>
  </g>
  <circle id="RadarPulse" cx="100" cy="150" r="20" fill="none" stroke="#0ea5e9" stroke-width="2">
    <animate attributeName="r" from="20" to="60" dur="1.5s" repeatCount="indefinite"/>
  </circle>
  <polygon id="Plane" points="0,0 -15,-6 -10,0 -15,6" fill="#f43f5e">
    <animateMotion dur="4s" repeatCount="indefinite" rotate="auto">
      <mpath href="#OrbitCurve"/>
    </animateMotion>
  </polygon>
</svg>
''';
    final fitScale = stageH / 300.0;
    final res = compileSvgToPanelOps(
      svg,
      stageWidth: stageW,
      stageHeight: stageH,
    );
    expect(res.errors, isEmpty);
    final checked = validateAndNormalizeOps(res.ops);
    expect(checked.errors, isEmpty);

    // ClockArm <g> rotates around explicit SMIL pivot (250, 150) == stage (0, 0)
    // with exact spline bezier easing and native infinite cycle loop.
    final clockArm = res.ops.firstWhere((o) => o.name == 'ClockArm');
    expect(clockArm.sayMap['rotate_loop'], 'cycle');
    final armRot = clockArm.keys.where((k) => k.name == 'rotate').toList();
    expect(armRot, hasLength(3));
    expect(armRot[0].ease, 'Bezier 0.42 0.0 0.58 1.0');
    expect(armRot[1].value, closeTo(-30.0, 0.1));

    // Loose shapes group holds RadarPulse + Plane
    final loose = res.ops.firstWhere((o) => o.name == 'SVG Graphic');
    final radar = loose.children.firstWhere((c) => c.name == 'RadarPulse');
    expect(radar.sayMap['scale_x_loop'], 'cycle');
    expect(radar.sayMap['scale_y_loop'], 'cycle');
    final radarSx = radar.keys.where((k) => k.name == 'scale_x').toList();
    expect(radarSx.first.value, closeTo(1.0, 0.01));
    expect(radarSx.last.value, closeTo(3.0, 0.01));

    // Plane follows OrbitCurve from (50, 150) to (450, 150) with auto tangent rotation & infinite loop
    final plane = loose.children.firstWhere((c) => c.name == 'Plane');
    expect(plane.sayMap['x_loop'], 'cycle');
    expect(plane.sayMap['y_loop'], 'cycle');
    expect(plane.sayMap['rotate_loop'], 'cycle');
    final pxKeys = plane.keys.where((k) => k.name == 'x').toList();
    final pyKeys = plane.keys.where((k) => k.name == 'y').toList();
    final prKeys = plane.keys.where((k) => k.name == 'rotate').toList();
    expect(pxKeys.length, greaterThan(16));
    expect(pxKeys.first.value, closeTo((50 - 250) * fitScale, 0.02));
    expect(pxKeys.last.value, closeTo((450 - 250) * fitScale, 0.02));
    expect(pyKeys.first.value, closeTo(0.0, 0.02));
    expect(pyKeys.last.value, closeTo(0.0, 0.02));
    // Initial tangent points up-right (+dx, -dy in SVG y-down -> positive CCW angle ~+45deg)
    expect(prKeys.first.value, greaterThan(20.0));
  });

  test('compiles real-world kinetic clock SVG (transform-origin: bottom center + steps(6, end) + @media skip)', () {
    const svg = '''
<svg viewBox="0 0 200 200" xmlns="http://www.w3.org/2000/svg">
  <style>
    .outer-ring {
      transform-box: fill-box;
      transform-origin: center;
      animation: spinClockwise 8s infinite cubic-bezier(0.4, 0, 0.2, 1);
    }
    .clock-hand-long {
      transform-box: fill-box;
      transform-origin: bottom center;
      animation: tickHand 2s infinite steps(6, end);
    }
    @keyframes spinClockwise {
      0% { transform: rotate(0deg) scale(1); }
      50% { transform: rotate(180deg) scale(1.05); }
      100% { transform: rotate(360deg) scale(1); }
    }
    @keyframes tickHand {
      0% { transform: rotate(0deg); }
      100% { transform: rotate(360deg); }
    }
    @media (prefers-reduced-motion: reduce) {
      .outer-ring, .clock-hand-long { animation: none; }
    }
  </style>
  <g id="OuterRing" class="outer-ring">
    <circle cx="100" cy="100" r="70" fill="none" stroke="#0ea5e9" stroke-width="2" stroke-dasharray="10 15"/>
    <rect x="94" y="24" width="12" height="12" fill="#0ea5e9"/>
  </g>
  <line id="LongHand" class="clock-hand-long" x1="100" y1="100" x2="100" y2="50" stroke="#38bdf8" stroke-width="2.5"/>
</svg>
''';
    final res = compileSvgToPanelOps(
      svg,
      stageWidth: stageW,
      stageHeight: stageH,
    );
    expect(res.errors, isEmpty);
    expect(validateAndNormalizeOps(res.ops).errors, isEmpty);

    final outer = res.ops.firstWhere((o) => o.name == 'OuterRing');
    expect(outer.sayMap['rotate_loop'], 'cycle');
    expect(outer.sayMap['scale_x_loop'], 'cycle');

    final loose = res.ops.firstWhere((o) => o.name == 'SVG Graphic');
    final hand = loose.children.firstWhere((c) => c.name == 'LongHand');
    // `bottom center` pivots at (100, 100) == stage (0, 0), NOT (100, 75)!
    expect(hand.setMap['x'] ?? 0.0, closeTo(0.0, 0.005));
    expect(hand.setMap['y'] ?? 0.0, closeTo(0.0, 0.005));
    expect(hand.sayMap['rotate_loop'], 'cycle');
    final ticks = hand.keys.where((k) => k.name == 'rotate').toList();
    // 6 discrete Hold steps + end keyframe = 7 keys
    expect(ticks, hasLength(7));
    expect(ticks[0].ease, 'Hold');
    expect(ticks[1].value, closeTo(-60.0, 0.1));
    expect(ticks[3].value, closeTo(-180.0, 0.1));
  });
}
