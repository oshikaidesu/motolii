// The cards whose inside the window draws itself, by the engine's card name.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/cards/audio_body.dart';
import 'package:motolii/inspector/cards/blend_preview.dart';
import 'package:motolii/inspector/cards/camera_view.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/cards/fill/fill_body.dart';
import 'package:motolii/inspector/cards/group_body.dart';
import 'package:motolii/inspector/cards/paths/paths_body.dart';
import 'package:motolii/inspector/cards/room_body.dart';
import 'package:motolii/inspector/cards/text/text_body.dart';
import 'package:motolii/inspector/cards/text/text_path_controls.dart'
    show textPathDrawn;
import 'package:motolii/inspector/cards/transform/anchor_box.dart';
import 'package:motolii/inspector/cards/transform/transform_body.dart';
import 'package:motolii/inspector/inspector_values.dart';

/// A card is here only when the window can show its values as a picture that is pulled to edit them, which a block
/// per value cannot (the author's rule, 2026-11-12). The card keeps its standard frame; [drawn] names the values the
/// inside and the fold show, and the card's other values stay blocks under them. [fold] is drawn inside the card's
/// standard fold, above the folded values it does not draw. [absorbs] names the card titles that this card shows
/// inline; those cards are suppressed from the main panel loop.
typedef HostCardSpec = ({
  Set<String> drawn,
  Set<String> absorbs,
  Widget Function(CardDeclaration) body,
  Widget Function(CardDeclaration)? fold,
  bool Function(InspectorValues, CardDeclaration)? defaultFolded,
  Widget? Function(InspectorValues, CardDeclaration)? collapsedSummary,
});

final hostCards = <String, HostCardSpec>{
  'Transform': (
    drawn: {...TransformBody.drawn, ...AnchorFold.drawn},
    absorbs: const {},
    body: (card) => TransformBody(card),
    fold: (card) => AnchorFold(card),
    defaultFolded: null,
    collapsedSummary: null,
  ),
  'Text': (
    drawn: {...TextBody.drawn, ...textPathDrawn},
    absorbs: const {},
    body: (card) => TextBody(card),
    fold: null,
    defaultFolded: null,
    collapsedSummary: null,
  ),
  // The optional cards keep their number tiles below the picture, as Trim Paths did.
  'Blending': (
    drawn: BlendPreview.drawn,
    absorbs: const {},
    body: (card) => BlendPreview(card),
    fold: null,
    defaultFolded: BlendPreview.isDefault,
    collapsedSummary: BlendPreview.collapsedSummary,
  ),
  'Paths': (
    drawn: PathsBody.drawn,
    absorbs: const {},
    body: (card) => PathsBody(card),
    fold: null,
    defaultFolded: null,
    collapsedSummary: null,
  ),
  'Camera': (
    drawn: CameraBody.drawn,
    absorbs: const {},
    body: (card) => CameraBody(card),
    fold: null,
    defaultFolded: null,
    collapsedSummary: null,
  ),
  'Room': (
    drawn: RoomBody.drawn,
    absorbs: const {},
    body: (card) => RoomBody(card),
    fold: null,
    defaultFolded: null,
    collapsedSummary: null,
  ),
  'Lighting': (
    drawn: RoomBody.drawn,
    absorbs: const {},
    body: (card) => RoomBody(card),
    fold: null,
    defaultFolded: null,
    collapsedSummary: null,
  ),
  'Fill': (
    drawn: FillBody.drawn,
    absorbs: const {'Stroke'},
    body: (card) => FillBody(card),
    fold: null,
    defaultFolded: null,
    collapsedSummary: null,
  ),
  'Audio': (
    drawn: AudioBody.drawn,
    absorbs: const {},
    body: (card) => AudioBody(card),
    fold: null,
    defaultFolded: null,
    collapsedSummary: null,
  ),
  'Group': (
    drawn: GroupBody.drawn,
    absorbs: const {},
    body: (card) => GroupBody(card),
    fold: null,
    defaultFolded: null,
    collapsedSummary: null,
  ),
};
