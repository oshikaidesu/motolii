// Per-frame stage snapshot: derives active camera, glyph edit overlay, ViewPainter, and StageDesk sync.
import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/stage/camera_gestures.dart'
    show cameraTargetOf;
import 'package:motolii/workspace/stage/draw_tools.dart';
import 'package:motolii/workspace/stage/stage_desk.dart';
import 'package:motolii/workspace/stage/stage_drag.dart';
import 'package:motolii/workspace/stage/stage_glyph_edit.dart';
import 'package:motolii/workspace/stage/stage_nav.dart';
import 'package:motolii/workspace/stage/stage_overlays.dart';
import 'package:motolii/workspace/stage/stage_trail.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/stage/view_painter.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/window/panel_layout.dart'
    show StageViewKey;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Resolved per-character / class-rule overlay snapshot for the active text layer.
class StageGlyphSnapshot {
  const StageGlyphSnapshot._({
    this.quads = const [],
    this.basis,
    this.range,
    this.scope,
  });

  static const empty = StageGlyphSnapshot._();

  final List<List<Offset>> quads;
  final ({Offset ex, Offset ey})? basis;
  final ({int cleanStart, int cleanEnd, int rawStart, int rawCount})? range;
  final ({String rule, Set<int> matched, Set<int> overridden, int? rep})? scope;

  String? get scopeLabel => scope == null ? null : '@${scope!.rule}';

  static StageGlyphSnapshot resolve(
    WorkspaceController ws,
    int? activeGlyphId,
    StageGlyphController glyphs,
  ) {
    if (activeGlyphId == null) return empty;
    final quads = stageTextGlyphQuads(ws, activeGlyphId);
    final raw = layerWord(ws, activeGlyphId, 'text');
    return StageGlyphSnapshot._(
      quads: quads,
      basis: stageTextGlyphBasis(ws, activeGlyphId),
      range: activeGlyphRange(raw, quads.length),
      scope: glyphs.classScopeState(
        activeGlyphId,
        raw,
        quads.length,
        layerWord(ws, activeGlyphId, 'text_styles'),
      ),
    );
  }
}

/// Immutable per-frame derived state computed once per StageView build.
class StageFrameSnapshot {
  const StageFrameSnapshot._({
    required this.view,
    required this.scene,
    required this.ws,
    required this.trail,
    required this.activeCam,
    required this.selectedIsCamera,
    required this.pickingTarget,
    required this.lockedTarget,
    required this.camActive,
    required this.inCamView,
    required this.editingThisPath,
    required this.croppingSelected,
    required this.editingThisGlyphs,
    required this.stageSelected,
    required this.liveHover,
    required this.parent,
    required this.crop,
    required this.glyph,
  });

  final StageViewport view;
  final ArtScene scene;
  final WorkspaceController ws;
  final StageTrailData? trail;
  final int? activeCam;
  final bool selectedIsCamera;
  final bool pickingTarget;
  final int? lockedTarget;
  final bool camActive;
  final bool inCamView;
  final bool editingThisPath;
  final bool croppingSelected;
  final bool editingThisGlyphs;
  final int? stageSelected;
  final int? liveHover;
  final int? parent;
  final List<double> crop;
  final StageGlyphSnapshot glyph;

  factory StageFrameSnapshot.resolve({
    required StageViewport view,
    required ArtScene scene,
    required WorkspaceController ws,
    required int? selected,
    required String? toolMake,
    required bool quiet,
    required int? hover,
    required int? editingPath,
    required int? cropping,
    required int? editingGlyphs,
    required int? activeGlyphId,
    required int? parent,
    required List<double> crop,
    required StageTrailData? trail,
    required StageGlyphController glyphs,
  }) {
    final activeCam = stageCameraLayer(ws, selected);
    final selectedIsCamera =
        selected != null && scene.layer(selected)?.kind == LayerKind.camera;
    final pickingTarget =
        ws.viewOf(StageViewKey.pickTarget, false) && activeCam != null;
    final lockedTarget = activeCam == null
        ? null
        : cameraTargetOf(ws, activeCam);
    final camActive = toolMake == 'camera' || pickingTarget;
    final inCamView = camActive && !ws.freeEye;
    return StageFrameSnapshot._(
      view: view,
      scene: scene,
      ws: ws,
      trail: trail,
      activeCam: activeCam,
      selectedIsCamera: selectedIsCamera,
      pickingTarget: pickingTarget,
      lockedTarget: lockedTarget,
      camActive: camActive,
      inCamView: inCamView,
      editingThisPath: editingPath != null && editingPath == selected,
      croppingSelected: cropping != null && cropping == selected,
      editingThisGlyphs: editingGlyphs != null && editingGlyphs == selected,
      stageSelected: is2dLayer(ws, selected) ? null : selected,
      liveHover: quiet ? null : hover,
      parent: parent,
      crop: crop,
      glyph: StageGlyphSnapshot.resolve(
        ws,
        quiet ? null : activeGlyphId,
        glyphs,
      ),
    );
  }

  ViewPainter painterOf(
    ViewPart part, {
    bool hasDesk = false,
    required bool grid,
    required bool safe,
    required bool alpha,
    required bool pivots,
    required String? toolMake,
    required bool playing,
    required bool scrubbing,
    required bool quiet,
    required int? hover,
    required StageDrag drag,
    required StageGlyphController glyphs,
  }) => ViewPainter(
    scene,
    view,
    editingThisPath ? null : stageSelected,
    hover == stageSelected ? null : hover,
    grid: grid,
    safe: safe,
    alpha: alpha,
    part: part,
    hasDesk: hasDesk,
    pivots: pivots,
    met: drag.met,
    gaps: drag.gaps,
    hideGizmos: quiet,
    keepCameraGizmos: playing && !scrubbing,
    trail: trail,
    parent: parent,
    grip: drag.heldGrip,
    crop: crop,
    cameraTarget: lockedTarget,
    cameraMode: camActive,
    editView: ws.freeEye,
    cameraOrbiting: drag.held?.by == 'orbit',
    cameraHover: (toolMake == 'camera' && inCamView) || pickingTarget
        ? hover
        : null,
    falloffRing: drag.falloffRing,
    liveTrailOverride: drag.liveTrailOverride,
    hoverTrailSeg: drag.hoverTrailSeg,
    glyphQuads: glyph.quads,
    glyphBasis: glyph.basis,
    glyphRangeStart: glyph.range?.cleanStart,
    glyphRangeEnd: glyph.range?.cleanEnd,
    glyphClassMatched: glyph.scope?.matched ?? const {},
    glyphOverridden: glyph.scope?.overridden ?? const {},
    glyphClassRep: glyph.scope?.rep,
    hoverGlyph: glyphs.hoverGlyph,
    showGlyphOutlines: editingThisGlyphs,
  );

  void syncDesk({
    required StageDesk desk,
    required double dpr,
    required int? texture,
    required int? selected,
    required bool grid,
    required bool safe,
    required bool pivots,
    required String? toolMake,
    required bool quiet,
    required bool editingPath,
    required int? hover,
    required DrawTools draw,
    required StageDrag drag,
  }) {
    desk.follow(ws, view, dpr: dpr, textured: texture != null);
    desk.pick(quiet ? null : selected, quiet ? null : liveHover);
    desk.overlay(
      buildStageDeskOverlaySpec(
        ws: ws,
        v: view,
        grid: grid,
        safe: safe,
        pivots: pivots,
        quiet: quiet,
        editingPath: editingPath,
        camActive: camActive,
        inCamView: inCamView,
        pickingTarget: pickingTarget,
        toolMake: toolMake,
        parent: parent,
        lockedTarget: lockedTarget,
        hover: hover,
        crop: crop,
        lasso: draw.lasso,
        heldGrip: drag.heldGrip,
        snapMet: drag.met,
      ),
    );
  }

  MouseCursor resolveCursor({
    required StageViewportNav nav,
    required String? toolMake,
    required bool quiet,
    required Offset? hoverLocal,
    required MouseCursor hoverCursor,
    required StageDrag drag,
    required Map<String, Offset> handles,
  }) => resolveStageCursor(
    midPanning: nav.midPanning,
    spacePanning: nav.spacePanning,
    spaceHeld: nav.spaceHeld,
    pickingTarget: pickingTarget,
    make: toolMake,
    inCamView: inCamView,
    activeCam: activeCam,
    liveHover: liveHover,
    quiet: quiet,
    hoverLocal: hoverLocal,
    hoverCursor: hoverCursor,
    drag: drag,
    handles: handles,
  );
}
