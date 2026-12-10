// Canonical layer-kind enum and capability getters shared across Inspector, Stage, and Timeline.
import 'dart:ui' show Color;

import 'package:motolii/skin/window_tokens.dart';

/// Every layer kind recognized across the Motolii UI (single source of truth).
enum LayerKind {
  shape('Shape'),
  text('Text'),
  image('Image'),
  video('Video'),
  solid('Solid'),
  light('Light'),
  camera('Camera'),
  environment('Environment'),
  group('Group'),
  particles('Particles'),
  audio('Audio');

  const LayerKind(this.displayName);

  /// Human-readable label shown in Inspector headers and multi-kind filter chips.
  final String displayName;

  /// Label/bar accent tone for this layer kind.
  Color get tone => switch (this) {
    LayerKind.shape => WindowTokens.toneShape,
    LayerKind.text => WindowTokens.toneText,
    LayerKind.image || LayerKind.video => WindowTokens.toneImage,
    LayerKind.solid => WindowTokens.toneShape,
    LayerKind.light => WindowTokens.toneText,
    LayerKind.camera => WindowTokens.toneCamera,
    LayerKind.environment => WindowTokens.toneText,
    LayerKind.group => WindowTokens.toneGroup,
    LayerKind.particles => WindowTokens.toneParticles,
    LayerKind.audio => WindowTokens.toneAudio,
  };

  /// Visual drawable layer that renders pixels or geometry on the stage.
  bool get isVisual => switch (this) {
    LayerKind.shape ||
    LayerKind.text ||
    LayerKind.image ||
    LayerKind.video ||
    LayerKind.solid => true,
    _ => false,
  };

  /// Pickable on the stage canvas with a transform bounding box.
  bool get hasTransformBox => isVisual || this == LayerKind.light;

  /// Supports vector stroke / outline cards.
  bool get canStroke =>
      this == LayerKind.shape ||
      this == LayerKind.text ||
      this == LayerKind.image;

  /// Supports interactive cropping handles on the stage.
  bool get canCrop => isVisual;

  /// Supports speed / time-stretch edits in the timeline.
  bool get canTimeStretch =>
      this != LayerKind.camera && this != LayerKind.group;

  /// Carries an audio track (waveform / volume / ducking).
  bool get canHaveAudio => this == LayerKind.video || this == LayerKind.audio;

  /// Placed in 2D/2.5D/3D stage space.
  bool get isSpatial =>
      isVisual || this == LayerKind.camera || this == LayerKind.light;
}

/// Convenience helper kept for existing call sites.
Color layerKindColor(LayerKind k) => k.tone;
