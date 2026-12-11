// The commands of the selected layers: save as a preset or element, remove, duplicate, split, group and ungroup, outline, sound extraction, ducking and sequencing.
import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/storage/io/unique_name.dart' show firstFree;
import 'package:motolii/workspace/commands/keyframe_edits.dart';
import 'package:motolii/workspace/inspector_feed/detach_audio_state.dart'
    show isDetachingAudio, runDetachAudio;
import 'package:motolii/workspace/state/document/command_writes.dart';
import 'package:motolii/workspace/state/effects.dart' show WorkspaceEffects;
import 'package:motolii/workspace/state/media/create_service.dart'
    show addElement, addLayer, elementFile, hasElement;
import 'package:motolii/workspace/state/ease/ease_writes.dart' show settleEase;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen, projectSession;
import 'package:motolii/workspace/state/layers/group_links.dart'
    show createLinkedGroup;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd, sayWord, setNumber;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerBounds, layerValue, layerWord;
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show stageLasts, stageLayers, stageParentOf;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    show
        loudnessOf,
        removeMarker,
        reorderLayer,
        setLayerVisible,
        setLayerVolume,
        topLevelIds;
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection;
import 'package:motolii/workspace/tool_panel/ease/ease_writer.dart'
    show easeStretches;
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/timeline/row_flags.dart' show RowFlags;
import 'package:motolii/workspace/workspace.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentPoint;

/// Shared eligibility predicates for menus and commands.
bool canOutlineLayer(WorkspaceController ws, int? id) =>
    projectOpen(ws) &&
    id != null &&
    layerWord(ws, id, 'kind') == 'shape' &&
    !const ['path', 'null', 'solid'].contains(layerWord(ws, id, 'shape'));

bool canUngroupLayers(WorkspaceController ws, Iterable<int> ids) =>
    projectOpen(ws) && ids.any((id) => layerWord(ws, id, 'shape') == 'null');

/// Normalizes a layer name into a valid element filename stem (engine forbids `/`, `\`, `:`).
String sanitizeElementName(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[/\\:]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return cleaned.isEmpty ? 'Element' : cleaned;
}

bool _hasAncestorIn(WorkspaceController ws, int id, Set<int> set) {
  var up = stageParentOf(ws, id);
  for (var hop = 0; up > 0 && hop < 64; hop++) {
    if (set.contains(up)) return true;
    up = stageParentOf(ws, up);
  }
  return false;
}

extension LayerCommands on WorkspaceState {
  Map<String, VoidCallback> layerCommands() {
    final ws = this.ws;
    // Groups the selected layers under a new null layer placed at their centre, as one undo step.
    // group, it is not a container of its own.
    // [mask] is 'mask' or 'exclude': the top layer's shape
    // then shows the others within it, or cuts them out. The engine side is group_mask in document/evaluate/evaluate.h.
    // See docs/design/alight_motion_ui.md.
    void group(String mask) {
      final rawAll = pickedLayers();
      if (!projectOpen(ws) || rawAll.isEmpty) return;
      final pickedSet = rawAll.toSet();
      // Keep only top-level selected items (skip children whose ancestor is also
      // selected so nested hierarchies stay intact instead of flattening).
      final all = <int>[
        for (final t in rawAll)
          if (!_hasAncestorIn(ws, t, pickedSet)) t,
      ];
      if (all.isEmpty) return;
      final firstParent = stageParentOf(ws, all.first);
      final commonParent = all.every((t) => stageParentOf(ws, t) == firstParent)
          ? firstParent
          : 0;
      final frames = [for (final t in all) ?layerBounds(ws, t)];
      final c = frames.isEmpty
          ? Offset(
              ws.composition.size.width / 2,
              ws.composition.size.height / 2,
            )
          : Offset(
              frames.map((f) => f[0]).reduce((a, b) => a + b) / frames.length,
              frames.map((f) => f[1]).reduce((a, b) => a + b) / frames.length,
            );
      final order = stageLayers(ws), top = order.lastIndexWhere(all.contains);
      if (top < 0) return;
      final rawPpu = (documentPoint(ws) ?? 1);
      final ppu = rawPpu.isFinite && rawPpu > 0 ? rawPpu : 1.0;
      groupBegin(ws);
      // The group's row takes the place of the top layer and the rest gather under it.
      for (final (i, t) in order.indexed.toList().reversed) {
        final past = order
            .sublist(math.min(i, top), top)
            .where((x) => !all.contains(x))
            .length;
        if (all.contains(t) && past > 0) {
          reorderLayer(ws, t, past.toDouble());
        }
      }
      ws.after(addLayer(ws, 'shape', 'null'), null, (g) => ws.select(g));
      if (top + 1 < order.length) {
        reorderLayer(ws, -1, (top + 1 - order.length).toDouble());
      }
      sayWord(ws, -1, 'name', mask.isEmpty ? 'Group' : 'Group and Mask');
      // The group's bar spans the finite bars of its members.
      final from = all
              .map((t) => layerValue(ws, t, 'start', 0) ?? 0)
              .reduce(math.min),
          maxEnd = all
              .map(
                (t) => (layerValue(ws, t, 'start', 0) ?? 0) + stageLasts(ws, t),
              )
              .reduce(math.max);
      setNumber(ws, -1, 'start', from);
      final span = math.max(1e-3, maxEnd - from);
      for (final n in const ['duration', 'element_length']) {
        setNumber(ws, -1, n, span);
      }
      if (mask.isNotEmpty) {
        sayWord(ws, -1, 'group_mask', mask);
      }
      final centre = ws.composition.size.center(Offset.zero);
      setNumber(ws, -1, 'x', (c.dx - centre.dx) / ppu);
      setNumber(ws, -1, 'y', (centre.dy - c.dy) / ppu);
      if (commonParent > 0) {
        setNumber(ws, -1, 'parent', commonParent.toDouble());
      }
      for (final t in all) {
        // Each layer follows the group and stays where it is.
        followLastAdded(ws, t);
      }
      ws.after(groupEnd(ws), (_, _) => ws.reread());
    }

    // Creates a group linked to the selected layers without changing their hierarchy or Z-order.
    void linkGroup() => createLinkedGroup(ws, pickedLayers());

    return {
      'thing.addAdjustment': () {
        if (!projectOpen(ws)) return;
        ws.adjustment();
      },
      'thing.saveLook': () {
        // Saves the layer as a preset on the Effects shelf, named after the layer.
        final l = ws.layer;
        if (!projectOpen(ws) || l == null) return;
        keepLook(ws, l.id, l.name, (done, why) {
          ws.notice = done ? 'Look kept: ${l.name}' : 'Not kept: $why';
          ws.reread();
        });
      },
      'thing.saveElement': () {
        // Saves the layer with its contents among the elements on the Create shelf.
        final l = ws.layer;
        if (!projectOpen(ws) || l == null) return;
        keepElement(ws, l.id, l.name, (done, why) {
          ws.notice = done
              ? 'Saved to My Elements: ${l.name}'
              : 'Not saved: $why';
          ws.reread();
        });
      },
      'thing.deactivate': () {
        final all = pickedLayers();
        if (!projectOpen(ws) || all.isEmpty) return;
        final byId = {for (final l in ws.layers) l.id: l};
        final flags = RowFlags(ws);
        // Audio layers toggle mute (volume) rather than visible so extracted sound tracks keep their kind.
        final audioIds = [
          for (final t in all)
            if (byId[t]?.kind == LayerKind.audio) t,
        ];
        final visualIds = [
          for (final t in all)
            if (byId[t]?.kind != LayerKind.audio) t,
        ];
        final leadVisual = visualIds.contains(ws.selected)
            ? ws.selected
            : visualIds.firstOrNull;
        final showVisual =
            leadVisual != null && (byId[leadVisual]?.hidden ?? false);
        final leadAudio = audioIds.contains(ws.selected)
            ? ws.selected
            : audioIds.firstOrNull;
        final unmuteAudio = leadAudio != null && flags.isAudioMuted(leadAudio);
        groupBegin(ws);
        for (final t in visualIds) {
          setLayerVisible(ws, t, showVisual);
        }
        for (final t in audioIds) {
          setLayerVolume(ws, t, unmuteAudio ? 1.0 : 0.0);
        }
        ws.after(groupEnd(ws));
      },
      'thing.remove': () {
        if (!projectOpen(ws)) return;
        if (ws.requests.selectedMarker.value case (final at, _)?) {
          // A selected marker is deleted first
          ws.requests.selectedMarker.value = null;
          return ws.after(removeMarker(ws, at));
        }
        if (ws.stretches.isNotEmpty) {
          // Deleting a selected stretch resets its easing to Linear without removing keyframes.
          final all = easeStretches(ws);
          if (all.isNotEmpty) {
            settleEase(ws, 'Linear', all, (_) {});
          }
          return;
        }
        // Selected keyframes are removed instead of the layer.
        if (ws.keys.isNotEmpty) return removeKeyframes(ws, ws.keys.toList());
        // All selected layers are removed in one undo step.
        final all = pickedLayers();
        // A group is removed together with the layers it holds, as copying does.
        final ts = [
          for (final id in {for (final id in all) ...ws.under(id), ...all}) id,
        ];
        if (ts.isEmpty) return;
        groupBegin(ws);
        for (final t in ts) {
          removeLayer(
            ws,
            t,
          ); // Does not wait for the result. Undo brings the layer back.
        }
        ws.after(groupEnd(ws));
        ws.select(
          null,
        ); // Nothing stays selected, so a second Delete removes nothing else.
      },
      'thing.duplicate': () {
        final all = topLevelIds(ws, pickedLayers()), made = <int>[];
        if (!projectOpen(ws) || all.isEmpty) return;
        var settled = 0;
        groupBegin(ws);
        for (final t in all) {
          ws.after(
            duplicateLayer(ws, t),
            (done, _) {
              settled++;
              if (settled < all.length || made.isEmpty) return;
              ws.select(
                made.last,
              ); // The new layers become selected, as in After Effects.
              if (made.length > 1) ws.pickMany(made);
              ws.notice = made.length == 1
                  ? 'Duplicated layer'
                  : 'Duplicated ${made.length} layers';
            },
            (one) {
              if (one > 0) made.add(one);
            },
          );
        }
        ws.after(groupEnd(ws));
      },
      'thing.duplicateLinked': () {
        // One-click linked instance: reuses an existing Element link or promotes the layer to an Element first.
        final l = ws.layer;
        if (!projectOpen(ws) || l == null) return;
        final at = l.inF / ws.composition.frameRate;
        void place(String file, String label) {
          ws.after(
            addElement(ws, file, at),
            (done, why) {
              if (!done && why.isNotEmpty) {
                ws.notice = 'Not duplicated: $why';
              }
            },
            (made) {
              ws.select(made);
              ws.notice = 'Linked copy added: $label';
            },
          );
        }

        final existing = layerWord(ws, l.id, 'element').trim();
        if (existing.isNotEmpty) {
          final fileName = existing.split('/').last;
          final stem = fileName.endsWith('.motolii')
              ? fileName.substring(0, fileName.length - 8)
              : fileName;
          final resolved = elementFile(ws, stem);
          if (resolved != null) {
            place(resolved, stem);
            return;
          }
        }
        final base = sanitizeElementName(l.name);
        final name = firstFree(
          base,
          (n) => hasElement(ws, n),
          (n) => '$base $n',
        );
        keepElement(ws, l.id, name, (done, why) {
          if (!done) {
            ws.notice = 'Not saved: $why';
            return;
          }
          final file = elementFile(ws, name);
          if (file == null) {
            ws.notice = 'Saved to My Elements: $name';
            ws.reread();
            return;
          }
          place(file, name);
        });
      },
      'thing.outline': () {
        // Alight Motion's Convert to Outline: turns a shape into a path of the outline it shows, whose points then belong to the Pen tool (doc_to_path).
        final t = ws.selected;
        if (!canOutlineLayer(ws, t)) return;
        ws.after(outlineLayer(ws, t!), (_, _) => ws.reread());
      },
      'thing.extractSound': () {
        // Unified with Detach Audio: extracts real standalone audio clip and mutes the video.
        final t = ws.selected;
        if (!projectOpen(ws) || t == null) return;
        if (layerWord(ws, t, 'kind') != 'video' || isDetachingAudio(t)) return;
        unawaited(runDetachAudio(ws, t));
      },
      'thing.group': () => group(''),
      'thing.linkGroup': linkGroup,
      'thing.groupMask': () => group('mask'),
      'thing.groupExclude': () => group('exclude'),
      'thing.ungroup': () {
        // Releases the layers of every selected group where they are and removes each null, as one undo step.
        if (!projectOpen(ws)) return;
        final groups = [
          for (final g in pickedLayers())
            if (layerWord(ws, g, 'shape') == 'null') g,
        ];
        if (groups.isEmpty) return;
        final groupSet = groups.toSet();
        final kids = <int>[];
        groupBegin(ws);
        // Pass 1: reparent every kept child while all groups still exist so
        // doc_parent preserves full ancestor world transforms across nested groups.
        for (final g in groups) {
          var grandParent = stageParentOf(ws, g);
          for (
            var hop = 0;
            grandParent > 0 && groupSet.contains(grandParent) && hop < 64;
            hop++
          ) {
            grandParent = stageParentOf(ws, grandParent);
          }
          for (final t in stageLayers(ws)) {
            if (stageParentOf(ws, t) == g && !groupSet.contains(t)) {
              setNumber(ws, t, 'parent', grandParent.toDouble());
              kids.add(t);
            }
          }
        }
        // Pass 2: remove all ungrouped null layers after reparenting completes.
        for (final g in groups) {
          removeLayer(ws, g);
        }
        ws.after(groupEnd(ws), (_, _) {
          ws.reread();
          if (kids.isNotEmpty) {
            applyLayerSelection(ws, kids, lead: kids.first);
          } else {
            ws.select(null);
          }
        });
      },
      'thing.unlinkElement': () {
        // The element becomes a plain group and no longer follows its file.
        final g = ws.selected;
        if (!projectOpen(ws) ||
            g == null ||
            layerWord(ws, g, 'element').isEmpty) {
          return;
        }
        ws.after(sayWord(ws, g, 'element', ''), (_, _) => ws.reread());
      },
      'thing.split': () {
        if (!projectOpen(ws)) return;
        final all = topLevelIds(ws, pickedLayers());
        if (all.isEmpty) return;
        final byId = {for (final l in ws.layers) l.id: l};
        final fps = ws.composition.frameRate;
        // Ableton Cmd+E: split at both ends of an active Time Selection, else at the playhead,
        // without stopping playback.
        final cuts = switch (ws.timeSelection) {
          (final a, final b)? when b > a => [b, a],
          _ => [ws.frame],
        };
        if (cuts.length == 1) {
          final cut = cuts.single;
          final targets = [
            for (final id in all)
              if (byId[id] case final l? when cut > l.inF && cut < l.outF) id,
          ];
          if (targets.isEmpty) return;
          final at = cut / fps;
          if (targets.length == 1) {
            ws.after(
              splitLayerAt(ws, targets.single, at),
              null,
              (made) => ws.select(made),
            );
            return;
          }
          final made = <int>[];
          var settled = 0;
          groupBegin(ws);
          for (final id in targets) {
            ws.after(
              splitLayerAt(ws, id, at),
              (done, _) {
                settled++;
                if (settled < targets.length || made.isEmpty) return;
                ws.select(made.last);
                if (made.length > 1) ws.pickMany(made);
              },
              (one) {
                if (one > 0) made.add(one);
              },
            );
          }
          ws.after(groupEnd(ws));
          return;
        }
        // Split back-to-front (b then a) so the original layer ID still covers `a`.
        var any = false;
        groupBegin(ws);
        for (final cut in cuts) {
          for (final id in all) {
            if (byId[id] case final l? when cut > l.inF && cut < l.outF) {
              splitLayerAt(ws, id, cut / fps);
              any = true;
            }
          }
        }
        if (any) {
          ws.after(groupEnd(ws));
        } else {
          groupEnd(ws);
        }
      },
      'layers.sequence': () {
        if (!projectOpen(ws)) return;
        ws.after(sequenceLayers(ws));
      },
      'sound.duck': () async {
        // Audacity's Auto Duck: lowers each selected video under the sound of all the other layers, whose loudness is read first.
        final all = pickedLayers();
        final doc = ws.document;
        final session = projectSession(ws);
        if (!projectOpen(ws) || all.isEmpty) return;
        for (final t in stageLayers(ws)) {
          if (!all.contains(t)) {
            if (!projectOpen(ws) ||
                ws.document != doc ||
                !identical(projectSession(ws), session)) {
              return;
            }
            await loudnessOf(ws, t);
          }
        }
        if (!projectOpen(ws) ||
            ws.document != doc ||
            !identical(projectSession(ws), session)) {
          return;
        }
        groupBegin(ws);
        for (final t in all) {
          ws.after(
            duckLayer(ws, t),
            (done, why) => done ? null : ws.notice = 'Not ducked: $why',
          );
        }
        ws.after(groupEnd(ws));
      },
    };
  }
}
