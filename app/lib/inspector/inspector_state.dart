import 'package:motolii/inspector/inspector_protocol.dart';

export 'package:motolii/skin/layer_kind.dart' show LayerKind;

enum KeyframeState { off, anim, at }

/// How multi-selected numeric edits apply to peer layers: relative offset ([delta]) or exact alignment ([set]).
enum MultiEditOp { delta, set }

/// The property that a value belongs to. All values of one property share one key mark.
/// The document's x, y, z belong to position; scale_x to scale_z to scale; rotate_x, rotate_y and rotate to rotation; anchor_x to anchor_z to anchor.
String propOf(String id) => _place.hasMatch(id)
    ? InspectorKey.value('position')
    : _axis.firstMatch(id)?.group(1) ?? id;
// Compiled once because propOf runs hundreds of times for every frame.
final _place = RegExp('^${InspectorKey.valuePrefix}[xyz]\$'),
    _axis = RegExp('^(${InspectorKey.valuePrefix}\\w+?)_[xyz]\$');
