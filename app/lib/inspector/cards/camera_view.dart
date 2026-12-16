// The Camera card's body: a single-row Track bar (dropdown + stage pick +
// keyframe diamond + Missing guard + Center offset reset). The remaining
// composite controls (Size, Perspective dolly-zoom, and the Depth Blur fold)
// are generated directly by ValuesCard from the engine schema.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart' show KeyframeState;
import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart';
import 'package:motolii/widgets/primitives/list_select.dart';

const _targetId = '${InspectorKey.valuePrefix}target';
const _xId = '${InspectorKey.valuePrefix}x';
const _yId = '${InspectorKey.valuePrefix}y';
const _zId = '${InspectorKey.valuePrefix}z';

const _watched = {_targetId, _xId, _yId, _zId};

/// Minimal Boxcam Camera card body: Track target bar only.
class CameraBody extends StatelessWidget {
  const CameraBody(this.card, {super.key});
  final CardDeclaration card;

  /// Suppresses the raw `target` row so target lock/release always preserves
  /// world framing without jumping.
  static const drawn = <String>{'target'};

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    return ListenableBuilder(
      listenable: Listenable.merge([
        for (final id in _watched) doc.watch(id),
        doc.watch(InspectorKey.keyed(_targetId)),
      ]),
      builder: (context, _) {
        final targetIdx = (doc.get(_targetId) ?? 0.0).round();
        final choices = doc.actions.layerChoices?.call() ?? const [];
        final missing = targetIdx < 0;
        final targetChoice = targetIdx > 0 && targetIdx <= choices.length
            ? choices[targetIdx - 1]
            : null;
        final hasOffset =
            (targetChoice != null || missing) &&
            ((doc.get(_xId) ?? 0.0).abs() > 0.5 ||
                (doc.get(_yId) ?? 0.0).abs() > 0.5 ||
                (doc.get(_zId) ?? 0.0).abs() > 0.5);
        final targetKey = doc.keys[_targetId] ?? KeyframeState.off;

        return _TargetBar(
          targetId: targetChoice?.id,
          targetName: targetChoice?.name,
          choices: [(0, 'Free'), for (final c in choices) (c.id, c.name)],
          missing: missing,
          hasOffset: hasOffset,
          keyState: targetKey,
          picking: doc.actions.pickingTarget,
          onToggleKey: () {
            final next = targetKey == KeyframeState.at
                ? KeyframeState.anim
                : KeyframeState.at;
            doc.setKey(_targetId, next);
          },
          onCenter: () => doc.setMany({_xId: 0.0, _yId: 0.0, _zId: 0.0}),
          onSelect: doc.actions.onSelectTarget,
          onPick: doc.actions.onPickTarget,
          onRelease: doc.actions.onReleaseTarget,
        );
      },
    );
  }
}

class _TargetBar extends StatelessWidget {
  const _TargetBar({
    required this.targetId,
    required this.targetName,
    required this.choices,
    required this.missing,
    required this.hasOffset,
    required this.keyState,
    required this.picking,
    required this.onToggleKey,
    required this.onCenter,
    required this.onSelect,
    required this.onPick,
    required this.onRelease,
  });
  final int? targetId;
  final String? targetName;
  final List<(int, String)> choices;
  final bool missing;
  final bool hasOffset;
  final KeyframeState keyState;
  final bool picking;
  final VoidCallback onToggleKey;
  final VoidCallback onCenter;
  final void Function(int? targetId)? onSelect;
  final VoidCallback? onPick;
  final VoidCallback? onRelease;

  @override
  Widget build(BuildContext context) {
    final locked = targetId != null && targetName != null;
    final dotColor = missing
        ? WindowTokens.alert
        : locked
        ? layerLabelColor(targetId!)
        : (picking ? WindowTokens.toneCamera : Grey.g44);
    final keyed = keyState != KeyframeState.off;
    final atKey = keyState == KeyframeState.at;
    return Container(
      margin: EdgeInsets.only(bottom: Shape.s(6)),
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(8),
        vertical: Shape.s(5),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.chipRadius),
        border: Border.all(
          color: missing
              ? WindowTokens.alert
              : (picking ? WindowTokens.toneCamera : WindowTokens.line),
        ),
      ),
      child: Row(
        children: [
          Pressable(
            key: const ValueKey('ws-camera-target-key'),
            tip: atKey ? 'Remove Track Keyframe' : 'Keyframe Track',
            onTap: onToggleKey,
            builder: (_, hot) => Padding(
              padding: EdgeInsets.only(right: Shape.s(6)),
              child: Transform.rotate(
                angle: math.pi / 4,
                child: Container(
                  width: Shape.z(6),
                  height: Shape.z(6),
                  decoration: BoxDecoration(
                    color: atKey
                        ? Accent.fill
                        : keyed
                        ? Accent.fill.withValues(alpha: 0.45)
                        : null,
                    border: Border.all(
                      color: atKey || keyed
                          ? Accent.fill
                          : (hot ? Grey.g91 : Grey.g44),
                      width: 1.1,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Container(
            width: Shape.z(6),
            height: Shape.z(6),
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          SizedBox(width: Shape.s(6)),
          Expanded(
            child: picking
                ? Text(
                    'Click a layer on Stage…',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.micro(Grey.g91).bold,
                  )
                : onSelect != null
                ? ListSelect<int>(
                    value: locked ? targetId! : 0,
                    options: choices,
                    onChanged: (id) => onSelect!(id == 0 ? null : id),
                    itemHeight: Shape.z(22),
                    minWidth: Shape.z(140),
                    builder: (_, st, _) => Row(
                      children: [
                        Text('Track', style: TextStyles.micro(Grey.g56)),
                        SizedBox(width: Shape.s(6)),
                        Expanded(
                          child: Text(
                            missing
                                ? 'Missing'
                                : (locked ? targetName! : 'Free'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: missing
                                ? TextStyles.micro(WindowTokens.alert).bold
                                : locked
                                ? TextStyles.micro(Grey.g91).bold
                                : TextStyles.micro(
                                    st.isHovered ? Grey.g91 : Grey.g63,
                                  ),
                          ),
                        ),
                        SizedBox(width: Shape.s(4)),
                        DisclosureTriangle(
                          open: true,
                          hot: st.isOpen || st.isHovered,
                        ),
                      ],
                    ),
                  )
                : Row(
                    children: [
                      Text('Track', style: TextStyles.micro(Grey.g56)),
                      SizedBox(width: Shape.s(6)),
                      Expanded(
                        child: Text(
                          missing ? 'Missing' : (locked ? targetName! : 'Free'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: missing
                              ? TextStyles.micro(WindowTokens.alert).bold
                              : locked
                              ? TextStyles.micro(Grey.g91).bold
                              : TextStyles.micro(Grey.g63),
                        ),
                      ),
                    ],
                  ),
          ),
          if (hasOffset) ...[
            SizedBox(width: Shape.s(4)),
            Chip(
              key: const ValueKey('ws-camera-center-target'),
              label: 'Center',
              look: ChipLook.tool,
              onTap: onCenter,
            ),
          ],
          if (onPick != null) ...[
            SizedBox(width: Shape.s(4)),
            Chip(
              key: const ValueKey('ws-camera-pick-target'),
              label: picking
                  ? 'Cancel'
                  : (locked || missing ? 'Change' : 'Pick'),
              look: picking ? ChipLook.action : ChipLook.tool,
              onTap: onPick,
            ),
          ],
          if ((locked || missing) && onRelease != null) ...[
            SizedBox(width: Shape.s(4)),
            Chip(
              key: const ValueKey('ws-camera-release-target'),
              label: '×',
              look: ChipLook.tool,
              onTap: onRelease,
            ),
          ],
        ],
      ),
    );
  }
}
