// The Edit menu's commands: undo and redo, cut, copy and paste (layers, keyframes, styles and code from the web), selecting all, and the work area.
import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard;
import 'package:flutter/widgets.dart';

import 'package:motolii/storage/io/pasteboard_files.dart'
    show clipboardFilePaths;
import 'package:motolii/storage/project/window_paths.dart'
    show clipboardFileThere;
import 'package:motolii/workspace/commands/keymap.dart' show isTextInputFocused;
import 'package:motolii/workspace/commands/undo_step_name.dart'
    show undoStepName;
import 'package:motolii/workspace/commands/keyframe_edits.dart';
import 'package:motolii/workspace/state/document/command_writes.dart';
import 'package:motolii/workspace/state/media/create_service.dart'
    show adaptCode;
import 'package:motolii/workspace/state/media/media_service.dart'
    show placeFileLayer;
import 'package:motolii/workspace/state/document/document_writes.dart'
    show requestUndo;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    show
        resetWorkArea,
        setWorkArea,
        setWorkAreaEndAt,
        setWorkAreaStartAt,
        toggleWorkClamp,
        topLevelIds;
import 'package:motolii/workspace/easing/ease_text.dart' show heard, said;
import 'package:motolii/workspace/state/ease/ease_writes.dart' show settleEase;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerEasingAt;
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection, visibleLayerOrder;
import 'package:motolii/workspace/tool_panel/ease/ease_tool_state.dart'
    show easeCopied;
import 'package:motolii/workspace/tool_panel/ease/ease_writer.dart'
    show easeStretches;
import 'package:motolii/workspace/workspace.dart';

extension EditCommands on WorkspaceState {
  Map<String, VoidCallback> editCommands() {
    final ws = this.ws;
    return {
      'edit.undo': () {
        if (typed(const UndoTextIntent(SelectionChangedCause.keyboard))) return;
        // Never fall through to document undo while a text/number editor has focus.
        if (isTextInputFocused()) return;
        requestUndo(
          ws,
          redo: false,
          then: (done, why) {
            if (done) {
              ws.notice = undoStepName(ws, 'Undone');
            } else if (why.isNotEmpty) {
              ws.notice = why;
            }
          },
        );
      },
      'edit.redo': () {
        if (typed(const RedoTextIntent(SelectionChangedCause.keyboard))) return;
        if (isTextInputFocused()) return;
        requestUndo(
          ws,
          redo: true,
          then: (done, why) {
            if (done) {
              ws.notice = undoStepName(ws, 'Redone');
            } else if (why.isNotEmpty) {
              ws.notice = why;
            }
          },
        );
      },
      'edit.cut': () {
        // Unless the user is typing text, copy the selected layer and then remove it, as one undo step each
        if (typed(
          const CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
        )) {
          return;
        }
        if (isTextInputFocused() || !projectOpen(ws)) return;
        // Cut stretches: copy easing and reset selected stretches to linear without deleting keyframes.
        if (ws.stretches.isNotEmpty) {
          final s = ws.stretch!;
          final easing = layerEasingAt(ws, s.layer, s.name, s.at);
          if (easing.isNotEmpty) easeCopied = heard(easing);
          final all = easeStretches(ws);
          if (all.isNotEmpty) {
            settleEase(ws, 'Linear', all, (_) {});
          }
          return;
        }
        // Cut keyframes: copy then delete
        if (ws.keys.isNotEmpty) {
          snapshotOsClipboard();
          copiedKeyframes = const [];
          copyKeyframes(ws, ws.keys);
          removeKeyframes(ws, ws.keys);
          return;
        }
        final picked = topLevelIds(ws, pickedLayers());
        if (picked.isEmpty) return;
        copiedKeyframes = const [];
        snapshotOsClipboard();
        if (picked.length == 1) {
          copiedThingSlots = const ['thing'];
          copyLayerThing(ws, picked.single);
        } else {
          final slots = <String>[];
          for (var i = 0; i < picked.length; i++) {
            final slot = i == 0 ? 'thing' : 'thing_$i';
            slots.add(slot);
            copyLayerThing(ws, picked[i], slot: slot);
          }
          copiedThingSlots = slots;
        }
        final ts = <int>{
          for (final id in picked) ...{...ws.under(id), id},
        };
        groupBegin(ws);
        for (final t in ts) {
          removeLayer(ws, t);
        }
        ws.after(groupEnd(ws));
        ws.select(null);
      },
      'edit.copy': () {
        if (typed(CopySelectionTextIntent.copy) || isTextInputFocused()) return;
        copiedKeyframes = const [];
        if (ws.stretches.isNotEmpty) {
          final s = ws.stretch!;
          final easing = layerEasingAt(ws, s.layer, s.name, s.at);
          if (easing.isNotEmpty) easeCopied = heard(easing);
          return;
        }
        if (ws.keys.isNotEmpty) {
          snapshotOsClipboard();
          copyKeyframes(ws, ws.keys);
        } else {
          copy();
        }
      },
      'edit.paste': () {
        if (typed(const PasteTextIntent(SelectionChangedCause.keyboard)) ||
            isTextInputFocused()) {
          return;
        }
        // Paste easing onto selected stretches.
        if (ws.stretches.isNotEmpty && easeCopied != null) {
          final all = easeStretches(ws);
          if (all.isNotEmpty) {
            settleEase(ws, said(easeCopied!), all, (_) {});
          }
          return;
        }
        // Pastes the app's own clipboard: the copied keyframes, else the copied layer at the playhead.
        // The pasted layer is selected.
        void own() {
          if (!mounted || !projectOpen(ws)) return;
          if (copiedKeyframes.isNotEmpty) {
            pasteKeyframes(ws);
          } else {
            final slots = copiedThingSlots.isNotEmpty
                ? [
                    for (final s in copiedThingSlots)
                      if (clipboardFileThere(s)) s,
                  ]
                : (clipboardFileThere('thing')
                      ? const ['thing']
                      : const <String>[]);
            if (slots.isEmpty) return;
            final at = ws.frame / ws.composition.frameRate;
            if (slots.length == 1) {
              ws.after(
                pasteLayer(ws, at, slot: slots.single),
                null,
                (made) => ws.select(made),
              );
              return;
            }
            final made = <int>[];
            var settled = 0;
            groupBegin(ws);
            for (final s in slots) {
              ws.after(
                pasteLayer(ws, at, slot: s),
                (_, _) {
                  settled++;
                  if (settled < slots.length || made.isEmpty) return;
                  ws.select(made.last);
                  if (made.length > 1) ws.pickMany(made);
                },
                (one) {
                  if (one > 0) made.add(one);
                },
              );
            }
            ws.after(groupEnd(ws));
          }
        }

        bool hasOwn() =>
            copiedKeyframes.isNotEmpty || clipboardFileThere('thing');
        bool sameFiles(List<String> a, List<String>? b) =>
            b != null &&
            a.length == b.length &&
            [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((x) => x);
        // Finder からコピーしたファイル、または画像データ (⌘⇧⌃4 のスクリーンショットなど) をクリップボードから拾って、
        // 1 ファイル 1 レイヤーとして置く. ただしアプリ内コピー後に変化していない古い OS クリップボードよりアプリ内コピーを優先。
        Future<bool> pasteFiles() async {
          final paths = await clipboardFilePaths();
          if (paths.isEmpty || !projectOpen(ws)) return false;
          if (hasOwn() && sameFiles(paths, filesWhenCopied)) return false;
          groupBegin(ws);
          for (final p in paths) {
            placeFileLayer(
              ws,
              file: p,
              verb: 'add',
              fit: false,
              stillSeconds: null,
              cut: null,
              settled: (done, why) {
                if (!done && why.isNotEmpty) {
                  ws.notice = 'Not taken: ${why.split(':').first}';
                }
              },
            );
          }
          ws.after(groupEnd(ws));
          return true;
        }

        // Code copied from the web is run by the engine's adapter (adapter.h), whatever it is written for.
        // Whatever was copied last wins.
        Clipboard.getData(Clipboard.kTextPlain).then((said) async {
          if (!mounted || !projectOpen(ws)) return;
          final code = said?.text ?? '';
          if (code.trim().isEmpty || code == textWhenCopied) {
            if (await pasteFiles()) return;
            return own();
          }
          _adaptPastedCode(code: code, pasteFiles: pasteFiles, own: own);
        });
      },
      'edit.copyStyle': () => copy(style: true),
      'edit.pasteStyle': () {
        // Applies to every selected layer as one undo step.
        final all = {...ws.many, ?ws.selected};
        if (!projectOpen(ws) || !clipboardFileThere('style') || all.isEmpty) {
          return;
        }
        groupBegin(ws);
        for (final t in all) {
          pasteStyleTo(ws, t);
        }
        ws.after(groupEnd(ws));
      },
      'edit.selectAll': () {
        if (typed(const SelectAllTextIntent(SelectionChangedCause.keyboard)) ||
            isTextInputFocused()) {
          return;
        }
        applyLayerSelection(ws, visibleLayerOrder(ws));
      },
      // Selects nothing, as a click below the rows does.
      // This is the only way to deselect when one layer covers the whole canvas.
      'edit.deselectAll': () {
        if (isTextInputFocused()) return;
        ws.requests.selectedMarker.value = null;
        ws.setTimeSelection(null, null);
        ws
          ..clearKeys()
          ..select(null);
      },
      // Removes the work area and closes the gap.
      'edit.extractWork': () {
        if (!projectOpen(ws)) return;
        ws.after(
          extractWorkArea(ws),
          (done, why) => done || why.isEmpty
              ? null
              : ws.notice = 'Not taken: ${why.split(':').first}',
        );
      },
      // After Effects' Cmd+Opt+B: "set work area to duration of selected layers or, if no layers are selected, set
      // work area to composition duration". It brings back the whole project after Extract Work Area, which otherwise takes two drags.
      'edit.workToPicked': () {
        if (!projectOpen(ws)) return;
        final picked = pickedLayers().toSet(),
            bars = [
              for (final l in ws.layers)
                if (picked.contains(l.id)) l,
            ];
        if (bars.isEmpty) {
          ws.after(resetWorkArea(ws));
          return;
        }
        final fps = ws.composition.frameRate;
        final from = bars.map((l) => l.inF).reduce(math.min) / fps;
        final to = bars.map((l) => l.outF).reduce(math.max) / fps;
        ws.after(setWorkArea(ws, from, to));
      },
      'edit.workStart': () {
        if (!projectOpen(ws)) return;
        ws.after(setWorkAreaStartAt(ws, ws.frame / ws.composition.frameRate));
      },
      'edit.workEnd': () {
        if (!projectOpen(ws)) return;
        ws.after(setWorkAreaEndAt(ws, ws.frame / ws.composition.frameRate));
      },
      'edit.workReset': () {
        if (!projectOpen(ws)) return;
        ws.after(resetWorkArea(ws));
      },
      'edit.clampToggle': () => toggleWorkClamp(ws),
    };
  }

  void _adaptPastedCode({
    required String code,
    required Future<bool> Function() pasteFiles,
    required VoidCallback own,
  }) {
    final targetId = ws.selected ?? 0;
    final targetName = targetId > 0
        ? (ws.layers.where((l) => l.id == targetId).firstOrNull?.name.trim() ??
              '')
        : '';
    ws.after(adaptCode(ws, targetId, code), (done, why) async {
      if (!mounted || !projectOpen(ws)) return;
      if (done) {
        ws.notice = targetId > 0
            ? 'Applied pasted code to ${targetName.isEmpty ? 'selected layer' : targetName}'
            : 'Added layer from pasted code';
        return;
      }
      if (why.contains('not code')) {
        if (await pasteFiles()) return;
        own();
      } else {
        ws.notice = 'Not taken: $why';
      }
    }, (made) => made > 0 ? ws.select(made) : null);
  }
}
