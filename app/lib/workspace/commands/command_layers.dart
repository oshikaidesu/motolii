// The commands of the selected layers: save as a preset or element, remove, duplicate, split, group and ungroup, outline, sound extraction, ducking and sequencing.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/storage/unique_name.dart' show firstFree;
import 'package:motolii/workspace/edits/keyframe_edits.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart' show ArtGeometry;
import 'package:motolii/workspace/state/document/command_writes.dart';
import 'package:motolii/workspace/state/effects.dart' show WorkspaceEffects;
import 'package:motolii/workspace/state/media/create_service.dart'
    show addElement, addLayer, elementFile, hasElement;
import 'package:motolii/workspace/state/ease/ease_writes.dart' show settleEase;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen, projectSession;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd, sayWord, setNumber;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerBounds, layerValue, layerWord;
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show stageLasts, stageLayers, stageParentOf, stagePointsPerUnit;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    show loudnessOf, removeMarker, reorderLayer, setLayerVisible;
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection;
import 'package:motolii/workspace/tool_panel/ease/ease_writer.dart'
    show easeStretches;
import 'package:motolii/workspace/workspace.dart';

/// Normalizes a layer name into a valid element filename stem (engine forbids `/`, `\`, `:`).
String sanitizeElementName(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[/\\:]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return cleaned.isEmpty ? 'Element' : cleaned;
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
      final all = pickedLayers();
      if (!projectOpen(ws) || all.isEmpty) return;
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
      final rawPpu = stagePointsPerUnit(ws);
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
      // The group's bar spans the bars of its layers, as a precomposed layer's does.
      final from = all
              .map((t) => layerValue(ws, t, 'start', 0) ?? 0)
              .reduce(math.min),
          ends = [
            for (final t in all)
              stageLasts(ws, t) < 0
                  ? double.infinity
                  : (layerValue(ws, t, 'start', 0) ?? 0) + stageLasts(ws, t),
          ];
      setNumber(ws, -1, 'start', from);
      // The group also keeps the length of its contents. Its Element card's Re-timing plays that content longer or shorter.
      // In Alight Motion a group is a scene of that length.
      if (ends.reduce(math.max).isFinite) {
        for (final n in const ['duration', 'element_length']) {
          setNumber(ws, -1, n, ends.reduce(math.max) - from);
        }
      }
      if (mask.isNotEmpty) {
        sayWord(ws, -1, 'group_mask', mask);
      }
      setNumber(ws, -1, 'x', (c.dx - ArtGeometry.centre.dx) / ppu);
      setNumber(ws, -1, 'y', (ArtGeometry.centre.dy - c.dy) / ppu);
      for (final t in all) {
        // Each layer follows the group and stays where it is.
        followLastAdded(ws, t);
      }
      ws.after(groupEnd(ws), (_, _) => ws.reread());
    }

    // Creates a group linked to the selected layers without changing their hierarchy or Z-order.
    void linkGroup() {
      final all = pickedLayers();
      if (!projectOpen(ws) || all.isEmpty) return;
      final order = stageLayers(ws), top = order.lastIndexWhere(all.contains);
      if (top < 0) return;
      groupBegin(ws);
      ws.after(addLayer(ws, 'shape', 'null'), null, (g) => ws.select(g));
      if (top + 1 < order.length) {
        reorderLayer(ws, -1, (top + 1 - order.length).toDouble());
      }
      sayWord(ws, -1, 'name', 'Linked Group');
      sayWord(ws, -1, 'group_apply', 'each');
      sayWord(ws, -1, 'group_links', all.join(' '));
      final from = all
              .map((t) => layerValue(ws, t, 'start', 0) ?? 0)
              .reduce(math.min),
          ends = [
            for (final t in all)
              stageLasts(ws, t) < 0
                  ? double.infinity
                  : (layerValue(ws, t, 'start', 0) ?? 0) + stageLasts(ws, t),
          ];
      setNumber(ws, -1, 'start', from);
      if (ends.reduce(math.max).isFinite) {
        setNumber(ws, -1, 'duration', ends.reduce(math.max) - from);
      }
      ws.after(groupEnd(ws), (_, _) {
        ws.reread();
        ws.notice =
            'Linked ${all.length} layer${all.length == 1 ? '' : 's'} to group';
      });
    }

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
        // Every selected layer takes the state opposite to the one clicked or first selected
        final hidden = ws.layers.any((l) => l.id == ws.selected && l.hidden);
        eachPicked((t) => setLayerVisible(ws, t, hidden));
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
        final all = pickedLayers(), made = <int>[];
        if (!projectOpen(ws) || all.isEmpty) return;
        groupBegin(ws);
        for (final t in all) {
          ws.after(duplicateLayer(ws, t), null, (one) {
            made.add(one);
            if (made.length < all.length) return;
            ws.select(
              made.last,
            ); // The new layers become selected, as in After Effects.
            if (made.length > 1) ws.pickMany(made);
            ws.notice = made.length == 1
                ? 'Duplicated layer'
                : 'Duplicated ${made.length} layers';
          });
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
        if (!projectOpen(ws) ||
            t == null ||
            layerWord(ws, t, 'kind') != 'shape' ||
            const [
              'path',
              'null',
              'solid',
            ].contains(layerWord(ws, t, 'shape'))) {
          return;
        }
        ws.after(outlineLayer(ws, t), (_, _) => ws.reread());
      },
      'thing.extractSound': () {
        // Moves a video's sound to a layer of its own and mutes the video.
        final t = ws.selected;
        if (!projectOpen(ws) || t == null) return;
        final kind = layerWord(ws, t, 'kind');
        if (kind != 'video' && kind != 'film') return;
        ws.after(extractSoundOf(ws, t), null, (made) => ws.select(made));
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
        final kids = <int>[];
        groupBegin(ws);
        for (final g in groups) {
          final grandParent = stageParentOf(ws, g);
          for (final t in stageLayers(ws)) {
            if (stageParentOf(ws, t) == g) {
              setNumber(ws, t, 'parent', grandParent.toDouble());
              kids.add(t);
            }
          }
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
        final all = pickedLayers();
        if (all.isEmpty) return;
        if (ws.playing) ws.playing = false;
        final byId = {for (final l in ws.layers) l.id: l};
        final targets = [
          for (final id in all)
            if (byId[id] case final l?
                when ws.frame > l.inF && ws.frame < l.outF)
              id,
        ];
        if (targets.isEmpty) return;
        final at = ws.frame / ws.composition.frameRate;
        if (targets.length == 1) {
          // The part after the playhead becomes selected.
          ws.after(
            splitLayerAt(ws, targets.single, at),
            null,
            (made) => ws.select(made),
          );
          return;
        }
        final made = <int>[];
        groupBegin(ws);
        for (final id in targets) {
          ws.after(splitLayerAt(ws, id, at), null, (one) {
            made.add(one);
            if (made.length < targets.length) return;
            ws.select(made.last);
            ws.pickMany(made);
          });
        }
        ws.after(groupEnd(ws));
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
