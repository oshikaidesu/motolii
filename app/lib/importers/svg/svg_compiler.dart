// Compiles standard SVG documents (groups, paths, gradients, text, images,
// clipPath/mask, CSS @keyframes, SMIL animations) into native Motolii PanelOps.
import 'dart:math' as math;

import 'package:flutter/animation.dart' show Cubic;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelKeySpec, PanelOp;
import 'package:path/path.dart' as p;
import 'package:path_parsing/path_parsing.dart'
    show PathProxy, writeSvgPathDataToPath;
import 'package:xml/xml.dart' show XmlCDATA, XmlDocument, XmlElement, XmlText;

part 'svg_css.dart';
part 'svg_css_anim.dart';
part 'svg_elements.dart';
part 'svg_geometry.dart';
part 'svg_masks.dart';
part 'svg_media_text.dart';
part 'svg_smil_anim.dart';
part 'svg_style.dart';

/// Result of compiling one SVG document into native Motolii ops.
typedef SvgImportResult = ({
  List<PanelOp> ops,
  List<String> errors,
  List<String> warnings,
});

/// Natural pixel dimensions of an image referenced by an SVG `<image>` element.
typedef SvgImageSize = ({double width, double height});

/// Compiles [svgSource] into editable native Motolii `group`, `shape` (`path`),
/// `text`, and `image` [PanelOp]s mapped accurately from the SVG `viewBox` to
/// the Motolii stage (`stageWidth × stageHeight`, origin at center).
SvgImportResult compileSvgToPanelOps(
  String svgSource, {
  required double stageWidth,
  required double stageHeight,
  String defaultName = 'SVG Graphic',
  String defaultPlace = '',
  int? behindLayer,
  int? aboveLayer,
  double? raiseBy,
  String? baseDir,
  SvgImageSize? Function(String path)? probeImageSize,
}) {
  final warnings = <String>[];
  final root = _parseXmlRoot(svgSource);
  if (root == null || root.tag != 'svg') {
    return (
      ops: const [],
      errors: const ['import_svg: expected a root <svg> element'],
      warnings: warnings,
    );
  }

  final vb = _parseViewBox(root);
  final fitScale = math.min(stageWidth / vb.w, stageHeight / vb.h);
  final strokeScale = 1080.0 / vb.h;
  final cx = vb.x + vb.w * 0.5;
  final cy = vb.y + vb.h * 0.5;

  final defs = _buildSvgDefs(root);
  final baseStyle = _SvgStyle.initial().mergeNode(root, defs);

  // Warn on malformed `data-trim` / `data-fade` ranges instead of silently dropping animation.
  void checkDataRanges(_XmlNode n) {
    for (final attr in const ['data-trim', 'data-fade']) {
      final raw = n.attrs[attr]?.trim();
      if (raw != null && raw.isNotEmpty && _parseTimeRange(raw) == null) {
        warnings.add(
          '<${n.tag}> $attr="$raw" ignored: expected "start..end" seconds (e.g. "0.15..0.60").',
        );
      }
    }
    for (final c in n.children) {
      checkDataRanges(c);
    }
  }

  checkDataRanges(root);

  final topGroups = <PanelOp>[];
  final looseChildren = <PanelOp>[];

  for (final child in root.children) {
    if (_skipTags.contains(child.tag)) continue;
    if (child.tag == 'g') {
      final grp = _compileGroup(
        child,
        defs: defs,
        parentStyle: baseStyle,
        parentMat: _Mat2D.identity,
        cx: cx,
        cy: cy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
        isTopLevel: true,
        fallbackPlace: defaultPlace,
        behindLayer: behindLayer,
        aboveLayer: aboveLayer,
        raiseBy: raiseBy,
        baseDir: baseDir,
        probeImageSize: probeImageSize,
      );
      if (grp != null) topGroups.add(grp);
    } else {
      final built = _compileNode(
        child,
        defs: defs,
        parentStyle: baseStyle,
        parentMat: _Mat2D.identity,
        cx: cx,
        cy: cy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
        baseDir: baseDir,
        probeImageSize: probeImageSize,
      );
      if (built != null) looseChildren.add(built);
    }
  }

  final out = <PanelOp>[];
  if (looseChildren.isNotEmpty) {
    out.add(
      PanelOp(
        op: 'group',
        name: defaultName,
        setMap: const {},
        sayMap: {'name': defaultName, 'space': '2d'},
        place: defaultPlace,
        behindLayer: behindLayer,
        aboveLayer: aboveLayer,
        raiseBy: raiseBy,
        children: looseChildren,
      ),
    );
  }
  out.addAll(topGroups);

  if (out.isEmpty) {
    return (
      ops: const [],
      errors: const [
        'import_svg: no supported SVG shapes (<path>, <rect>, <circle>, <ellipse>, <line>, <polyline>, <polygon>), <use>, <text>, or <image> elements found',
      ],
      warnings: warnings,
    );
  }
  return (ops: out, errors: const [], warnings: warnings);
}

const _skipTags = {
  'defs',
  'style',
  'title',
  'desc',
  'metadata',
  'clippath',
  'mask',
  'lineargradient',
  'radialgradient',
  'filter',
  'symbol',
  'animate',
  'animatetransform',
  'animatemotion',
  'set',
};
