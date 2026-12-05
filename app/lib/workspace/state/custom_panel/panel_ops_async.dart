// Atomic async PanelOp batch executor (SVG expansion, pre-flight validation,
// single engine undo step, and post-commit UI ops) for ACP agents & Vism panels.
// 詳細: docs/design/custom_panels.md
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/importers/svg/svg_compiler.dart'
    show compileSvgToPanelOps, probeImageSizeFromBytes;
import 'package:motolii/storage/agent/agent_files.dart'
    show fileExistsOnDisk, resolveAgentFontFile, resolveAgentWorkspacePath;
import 'package:motolii/storage/host_platform.dart' show tempFolder;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show readBytesAt, readTextIfThere;
import 'package:motolii/widgets/custom_ui/panel_node.dart' show PanelOp;
import 'package:motolii/workspace/state/art_scene.dart' show ArtGeometry;
import 'package:motolii/workspace/state/custom_panel/custom_panel_service.dart'
    show
        applyPanelUiOp,
        dispatchCommonDocOp,
        normalizePanelColorWord,
        relationLabel,
        resolveRelationScript,
        validatePanelOpPaths;
import 'package:motolii/workspace/state/engine_access.dart'
    show ownFolder, shelvesFolder;
import 'package:motolii/workspace/state/mcp/motolii_ops_schema.dart'
    show validateAndNormalizeOps;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Returns the ID of the bottom-most layer if it is a full-frame opaque
/// background shape/image covering >=90% of the stage, or null otherwise.
int? _bottomFullFrameBackground(WorkspaceController ws) {
  final m = ws.inside;
  if (m == null || ws.layers.isEmpty) return null;
  final bottom = ws.layers.last;
  final kind = m.word(bottom.id, 'kind');
  if (kind != 'shape' && kind != 'image') return null;
  if (m.word(bottom.id, 'fill') == 'none') return null;
  final pt = m.point;
  final b = m.bounds(bottom.id);
  if (b == null || b.length < 4 || pt <= 0) return null;
  final compW = ArtGeometry.comp.width;
  final compH = ArtGeometry.comp.height;
  return b[2] >= compW * 0.9 && b[3] >= compH * 0.9 ? bottom.id : null;
}

typedef PanelOpsBatchResult = ({
  bool ok,
  String error,
  List<Map<String, Object?>> created,
  List<String> normalized,
  List<String> warnings,
});

/// Applies rich [PanelOp] batches (including compact `add`/`update` with unified
/// `props`/`say`/`set`/`keys`/`fx`/`raise` and nested `group` with `children`)
/// atomically inside a single engine undo step after 0ms pre-flight validation.
Future<PanelOpsBatchResult> applyPanelOpsAsync(
  WorkspaceController ws,
  List<PanelOp> rawOps,
) async {
  final m = ws.inside;
  if (m == null || m.isClosed || rawOps.isEmpty) {
    return (
      ok: true,
      error: '',
      created: const <Map<String, Object?>>[],
      normalized: const <String>[],
      warnings: const <String>[],
    );
  }
  final pt = m.point;
  final safePt = (pt.isFinite && pt > 0) ? pt : 1.0;
  final stageW = WorkspaceController.comp.width / safePt;
  final stageH = WorkspaceController.comp.height / safePt;
  final workspaceCwd =
      (ws.documentFolder != null && ws.documentFolder!.isNotEmpty)
      ? ws.documentFolder!
      : ownFolder();
  final allowedReadRoots = <String>[ownFolder(), shelvesFolder(), tempFolder];
  final expandedOps = <PanelOp>[];
  final svgErrors = <String>[];
  final svgWarnings = <String>[];
  for (var i = 0; i < rawOps.length; i++) {
    final o = rawOps[i];
    if (o.op == 'import_svg' || o.op == 'svg') {
      var source = o.svg.trim().isNotEmpty ? o.svg : o.word;
      String? resolvedSvgPath;
      if (o.file.trim().isNotEmpty) {
        resolvedSvgPath = resolveAgentWorkspacePath(
          o.file.trim(),
          workspaceCwd,
          allowedReadRoots,
        );
        if (resolvedSvgPath == null) {
          svgErrors.add(
            'ops[$i] import_svg: path "${o.file}" is outside allowed workspace folders',
          );
          continue;
        }
      }
      if (source.trim().isEmpty && resolvedSvgPath != null) {
        final diskText = readTextIfThere(resolvedSvgPath);
        if (diskText == null) {
          svgErrors.add('ops[$i] import_svg: file not found "${o.file}"');
          continue;
        }
        source = diskText;
      }
      if (source.trim().isEmpty) {
        svgErrors.add(
          'ops[$i] import_svg: provide inline `svg` markup or `file` path',
        );
        continue;
      }
      final baseDir = resolvedSvgPath != null && resolvedSvgPath.contains('/')
          ? resolvedSvgPath.substring(0, resolvedSvgPath.lastIndexOf('/'))
          : null;
      final compiled = compileSvgToPanelOps(
        source,
        stageWidth: stageW,
        stageHeight: stageH,
        defaultName: o.name.isNotEmpty ? o.name : 'SVG Graphic',
        defaultPlace: o.place,
        behindLayer: o.behindLayer,
        aboveLayer: o.aboveLayer,
        raiseBy: o.raiseBy,
        baseDir: baseDir,
        probeImageSize: (path) {
          final safeImg = resolveAgentWorkspacePath(
            path,
            baseDir ?? workspaceCwd,
            allowedReadRoots,
          );
          if (safeImg == null) return null;
          final head = readBytesAt(safeImg, 0, 65536);
          return head == null ? null : probeImageSizeFromBytes(head);
        },
      );
      svgErrors.addAll(compiled.errors.map((e) => 'ops[$i] $e'));
      svgWarnings.addAll(compiled.warnings);
      expandedOps.addAll(compiled.ops);
    } else {
      expandedOps.add(o);
    }
  }
  if (svgErrors.isNotEmpty) {
    return (
      ok: false,
      error:
          'SVG import failed (no changes applied):\n- ${svgErrors.join('\n- ')}',
      created: const <Map<String, Object?>>[],
      normalized: const <String>[],
      warnings: svgWarnings,
    );
  }
  final existingKinds = <int, String>{
    for (final l in ws.layers)
      l.id: () {
        final k = m.word(l.id, 'kind');
        return k.isNotEmpty ? k : l.kind.name;
      }(),
  };
  final checked = validateAndNormalizeOps(
    expandedOps,
    existingLayerKinds: existingKinds,
    resolveFont: (req) => resolveAgentFontFile(
      req,
      documentFolder: ws.documentFolder,
      preferredFont: ws.inks.titleFace,
    ),
    fileExists: fileExistsOnDisk,
  );
  // Enforce workspace path boundary and strict `later` allowlist AFTER normalization.
  final pathErrors = validatePanelOpPaths(ws, checked.ops);
  final allErrors = [...checked.errors, ...pathErrors];
  if (allErrors.isNotEmpty) {
    return (
      ok: false,
      error:
          'Pre-flight validation failed (no changes applied):\n- ${allErrors.join('\n- ')}',
      created: const <Map<String, Object?>>[],
      normalized: checked.normalized,
      warnings: [...svgWarnings, ...checked.warnings],
    );
  }
  final ops = checked.ops;
  var grouped = false;
  Future<(int, String)>? lastAnswer;
  final tracked = <(Future<(int, String)>, String)>[];
  final created = <Map<String, Object?>>[];
  final existingLayerCount = ws.layers.length;

  // Register `m.answered(ticket)` immediately on issue: each engine ticket reports
  // its answer once, so calling `answered` later on an already-consumed ticket hangs.
  Future<(int, String)> track(int ticket, String label) {
    final fut = m
        .answered(ticket)
        .timeout(
          const Duration(seconds: 30),
          onTimeout: () => (0, 'Engine timed out waiting for $label'),
        );
    lastAnswer = fut;
    tracked.add((fut, label));
    return fut;
  }

  final pendingFx = <int, String>{};
  final stackIds = <int>[for (final l in ws.layers) l.id];

  bool engineAlive() => identical(ws.inside, m) && !m.isClosed;

  void sendSay(int layer, String name, String rawWord) {
    final word = normalizePanelColorWord(name, rawWord);
    if (name == 'fx') pendingFx[layer] = word;
    track(
      m.later('say', layer: layer, name: name, word: word),
      'say(layer:$layer, $name="$word")',
    );
  }

  void appendFx(int layer, List<String> files) {
    final cur =
        pendingFx[layer] ?? (layer >= 0 ? m.word(layer, 'fx').trim() : '');
    final joined = files.join(' ');
    sendSay(layer, 'fx', cur.isEmpty ? joined : '$cur $joined');
  }

  void ensureGroup() {
    if (!grouped) {
      m.later('together', number: 1);
      grouped = true;
    }
  }

  Future<(bool, String)> closeGroup() async {
    if (!grouped) return (true, '');
    grouped = false;
    final t = m.later('together', number: 0);
    final closeFut = m
        .answered(t)
        .timeout(
          const Duration(seconds: 30),
          onTimeout: () => (0, 'Engine timed out closing edit batch'),
        );
    lastAnswer = closeFut;
    final (code, why) = await closeFut;
    if (code != 0) return (true, why);
    for (final (fut, label) in tracked) {
      final (c, err) = await fut;
      if (c == 0) {
        final detail = err.trim().isNotEmpty ? err.trim() : why.trim();
        return (
          false,
          detail.isNotEmpty ? '$label: $detail' : '$label refused by engine',
        );
      }
    }
    return (false, why);
  }

  // C++ doc_raise is idempotent at stack ends, so just skip zero deltas.
  void maybeRaise(int layer, double delta) {
    if (!delta.isFinite || delta == 0) return;
    track(
      m.later('raise', layer: layer, number: delta),
      'raise(layer:$layer, $delta)',
    );
    final cur = stackIds.indexOf(layer);
    if (cur >= 0) {
      stackIds.removeAt(cur);
      final target = (cur - delta.round()).clamp(0, stackIds.length);
      stackIds.insert(target, layer);
    }
  }

  /// Resolves semantic stacking (`place: "back"|"front"`, `behind: <id>`,
  /// `above: <id>`, or numeric `raise`).
  void applyStacking(int layer, PanelOp o, {required bool newlyCreated}) {
    final total = existingLayerCount + created.length;
    if (o.place == 'back' || o.place == 'bottom' || o.place == 'behind') {
      // If the bottom-most existing layer is a full-frame opaque background
      // shape/image (e.g. a wallpaper gradient rect), place right ABOVE it so
      // backdrop typography sits behind the hero without being hidden behind
      // the wallpaper!
      final bgLayer = _bottomFullFrameBackground(ws);
      if (bgLayer != null && bgLayer != layer) {
        final idx = stackIds.indexOf(bgLayer);
        if (idx > 0 && newlyCreated) {
          maybeRaise(layer, -idx.toDouble());
          return;
        }
      }
      maybeRaise(layer, -(total + 16).toDouble());
      return;
    }
    if (o.place == 'front' || o.place == 'top') {
      maybeRaise(layer, (total + 16).toDouble());
      return;
    }
    if (o.behindLayer case final target? when target > 0) {
      final idx = stackIds.indexOf(target);
      if (idx >= 0) {
        if (newlyCreated) {
          final cur = stackIds.indexOf(layer);
          final steps = cur >= 0 ? (idx - cur) : (idx + 1);
          if (steps > 0) maybeRaise(layer, -steps.toDouble());
        } else {
          final cur = stackIds.indexOf(layer);
          if (cur >= 0 && cur < idx) {
            maybeRaise(layer, -(idx - cur).toDouble());
          } else if (cur > idx + 1) {
            maybeRaise(layer, (cur - idx - 1).toDouble());
          }
        }
        return;
      }
      maybeRaise(layer, -(total + 16).toDouble());
      return;
    }
    if (o.aboveLayer case final target? when target > 0) {
      final idx = stackIds.indexOf(target);
      if (idx >= 0) {
        if (newlyCreated) {
          final cur = stackIds.indexOf(layer);
          final steps = cur >= 0 ? (idx - 1 - cur) : idx;
          if (steps > 0) maybeRaise(layer, -steps.toDouble());
        } else {
          final cur = stackIds.indexOf(layer);
          if (cur > idx) {
            maybeRaise(layer, (cur - idx).toDouble());
          } else if (cur >= 0 && cur < idx - 1) {
            maybeRaise(layer, -(idx - 1 - cur).toDouble());
          }
        }
        return;
      }
    }
    if (o.raiseBy != null && o.raiseBy != 0) {
      maybeRaise(layer, o.raiseBy!);
    }
  }

  bool hasStacking(PanelOp o) =>
      o.place.isNotEmpty ||
      o.behindLayer != null ||
      o.aboveLayer != null ||
      (o.raiseBy != null && o.raiseBy != 0);

  void applyInlineProps(
    int layer,
    PanelOp o, {
    bool includeRaise = true,
    bool newlyCreated = false,
  }) {
    if (o.name.isNotEmpty && !o.sayMap.containsKey('name')) {
      sendSay(layer, 'name', o.name);
    }
    for (final e in o.sayMap.entries) {
      sendSay(layer, e.key, e.value);
    }
    for (final e in o.setMap.entries) {
      track(
        m.later('set', layer: layer, name: e.key, number: e.value),
        'set(layer:$layer, ${e.key}=${e.value})',
      );
    }
    for (final k in o.keys) {
      track(
        m.later(
          'key',
          layer: layer,
          name: k.name,
          word: '${k.at}',
          number: k.value,
        ),
        'key(layer:$layer, ${k.name}@${k.at}=${k.value})',
      );
    }
    for (final k in o.keys) {
      if (k.ease.isNotEmpty) {
        track(
          m.later(
            'easing',
            layer: layer,
            name: k.name,
            number: k.at,
            word: k.ease,
          ),
          'easing(layer:$layer, ${k.name}@${k.at}="${k.ease}")',
        );
      }
    }
    if (o.fxFiles.isNotEmpty) {
      appendFx(layer, o.fxFiles);
    }
    if (includeRaise && hasStacking(o)) {
      applyStacking(layer, o, newlyCreated: newlyCreated);
    }
  }

  Future<int?> createLayerOrGroup(PanelOp o, {int? parentId}) async {
    if (!engineAlive()) throw StateError('Project closed during batch');
    ensureGroup();
    if (o.op == 'group') {
      final (groupId, _) = await track(
        m.later('add', name: 'shape', word: 'null'),
        'add(group "${o.name}")',
      );
      if (!engineAlive()) throw StateError('Project closed during batch');
      if (groupId <= 0) return null;
      stackIds.insert(0, groupId);
      final label = o.sayMap['name'] ?? (o.name.isNotEmpty ? o.name : 'Group');
      created.add({'id': groupId, 'name': label, 'kind': 'group'});
      // Attach parent BEFORE applying inline props: C++ doc_parent rewrites
      // x/y/z/size relative to the new parent using cached values, which would
      // wipe coordinates set before parenting inside the same transaction.
      if (parentId != null && parentId > 0) {
        track(
          m.later(
            'set',
            layer: groupId,
            name: 'parent',
            number: parentId.toDouble(),
          ),
          'set(layer:$groupId, parent=$parentId)',
        );
      }
      // Create and parent inline children while the new group is still at
      // identity (0, 0, scale 1) so C++ doc_parent does not inverse-transform
      // child local coordinates against the group's offset/animated transform.
      for (final child in o.children) {
        await createLayerOrGroup(child, parentId: groupId);
      }
      applyInlineProps(groupId, o, includeRaise: false, newlyCreated: true);
      for (final existingId in o.layers) {
        if (existingId <= 0) continue;
        track(
          m.later(
            'set',
            layer: existingId,
            name: 'parent',
            number: groupId.toDouble(),
          ),
          'set(layer:$existingId, parent=$groupId)',
        );
      }
      // doc_raise moves the whole group + descendants together, so call it once
      // after children are attached.
      if (hasStacking(o) &&
          (existingLayerCount > 0 || created.length > o.children.length + 1)) {
        applyStacking(groupId, o, newlyCreated: true);
      }
      return groupId;
    }

    if (o.kind.isEmpty && o.file.isEmpty) return null;
    final addFut = track(
      m.later('add', name: o.kind, word: o.file),
      'add(${o.kind}:${o.file})',
    );
    final hasExtra =
        parentId != null ||
        o.name.isNotEmpty ||
        o.sayMap.isNotEmpty ||
        o.setMap.isNotEmpty ||
        o.keys.isNotEmpty ||
        o.fxFiles.isNotEmpty ||
        hasStacking(o) ||
        o.children.isNotEmpty;
    final (newId, _) = await addFut;
    if (!engineAlive()) throw StateError('Project closed during batch');
    if (newId <= 0) return null;
    stackIds.insert(0, newId);
    final label = o.sayMap['name'] ?? (o.name.isNotEmpty ? o.name : o.kind);
    created.add({'id': newId, 'name': label, 'kind': o.kind});
    if (hasExtra) {
      // Attach parent BEFORE applying inline props so doc_parent does not
      // overwrite the child's x/y/z/size/keys inside the same undo group.
      if (parentId != null && parentId > 0) {
        track(
          m.later(
            'set',
            layer: newId,
            name: 'parent',
            number: parentId.toDouble(),
          ),
          'set(layer:$newId, parent=$parentId)',
        );
      }
      applyInlineProps(
        newId,
        o,
        includeRaise: o.children.isEmpty,
        newlyCreated: true,
      );
      for (final child in o.children) {
        await createLayerOrGroup(child, parentId: newId);
      }
      if (o.children.isNotEmpty &&
          hasStacking(o) &&
          (existingLayerCount > 0 || created.length > o.children.length + 1)) {
        applyStacking(newId, o, newlyCreated: true);
      }
    }
    return newId;
  }

  var ok = true;
  var why = '';
  try {
    for (final o in ops) {
      if (!engineAlive()) throw StateError('Project closed during batch');
      final isStandaloneUndo =
          o.op == 'undo' ||
          o.op == 'redo' ||
          o.op == 'jump_history' ||
          (o.op == 'later' &&
              (o.name == 'undo' ||
                  o.name == 'redo' ||
                  o.name == 'jump_history'));
      if (isStandaloneUndo) {
        final (closedOk, closedWhy) = await closeGroup();
        if (!engineAlive()) throw StateError('Project closed during batch');
        if (!closedOk) {
          ok = false;
          why = closedWhy;
          break;
        }
        final call = o.op == 'later' ? o.name : o.op;
        final (code, err) = await track(
          call == 'jump_history'
              ? m.later('jump_history', number: o.value ?? o.at ?? 0)
              : m.later(call),
          call,
        );
        if (code == 0) {
          ok = false;
          why = err;
          break;
        }
        continue;
      }
      if (dispatchCommonDocOp(
        m,
        op: o.op,
        layer: o.layer,
        name: o.name,
        word: o.word,
        file: o.file,
        ease: o.ease,
        mode: o.mode,
        value: o.value,
        at: o.at,
        x: o.x,
        y: o.y,
        fxFiles: o.fxFiles,
        ensureGroup: ensureGroup,
        onTicket: track,
        appendFx: appendFx,
      )) {
        continue;
      }
      switch (o.op) {
        case 'group':
        case 'add':
          await createLayerOrGroup(o);
        case 'update':
          ensureGroup();
          applyInlineProps(o.layer, o);
        case 'set':
          if (o.name.isNotEmpty && (o.value != null || o.word.isNotEmpty)) {
            ensureGroup();
            if (o.value == null && o.word.isNotEmpty) {
              sendSay(o.layer, o.name, o.word);
            } else {
              track(
                m.later(
                  'set',
                  layer: o.layer,
                  name: o.name,
                  number: o.value ?? 0,
                  word: normalizePanelColorWord(o.name, o.word),
                ),
                'set(layer:${o.layer}, ${o.name}=${o.value})',
              );
            }
          } else if (o.setMap.isNotEmpty || o.sayMap.isNotEmpty) {
            ensureGroup();
            applyInlineProps(o.layer, o);
          }
        case 'say':
          if (o.name.isNotEmpty) {
            ensureGroup();
            sendSay(o.layer, o.name, o.word);
          } else if (o.sayMap.isNotEmpty) {
            ensureGroup();
            applyInlineProps(o.layer, o);
          }
        case 'relate':
          final rawScript = o.file.isNotEmpty
              ? o.file
              : (o.word.isNotEmpty ? o.word : (o.sayMap['script'] ?? ''));
          if (rawScript.isNotEmpty && o.layers.isNotEmpty) {
            ensureGroup();
            final scriptPath = resolveRelationScript(m.relations, rawScript);
            final label = relationLabel(o.sayMap['name'] ?? o.name, scriptPath);
            final (relId, _) = await track(
              m.later('add', name: 'behaviour', word: 'relate'),
              'relate(add "$label")',
            );
            if (relId > 0) {
              created.add({'id': relId, 'name': label, 'kind': 'behaviour'});
              sendSay(relId, 'script', scriptPath);
              sendSay(relId, 'name', label);
              final strength = o.value ?? o.setMap['strength'] ?? 1.0;
              track(
                m.later(
                  'set',
                  layer: relId,
                  name: 'strength',
                  number: strength,
                ),
                'set(layer:$relId, strength=$strength)',
              );
              track(
                m.later('relate', layer: relId, word: o.layers.join(' ')),
                'relate(layer:$relId, members="${o.layers.join(' ')}")',
              );
              applyInlineProps(
                relId,
                o.copyWith(
                  name: '',
                  sayMap: {
                    for (final e in o.sayMap.entries)
                      if (e.key != 'script' && e.key != 'name') e.key: e.value,
                  },
                  setMap: {
                    for (final e in o.setMap.entries)
                      if (e.key != 'strength') e.key: e.value,
                  },
                ),
                includeRaise: false,
              );
              if (o.layer > 0) {
                track(
                  m.later('lead', layer: relId, number: o.layer.toDouble()),
                  'lead(layer:$relId, leader=${o.layer})',
                );
              }
            }
          }
      }
    }
    if (ok && grouped) {
      final (closedOk, closedWhy) = await closeGroup();
      ok = closedOk;
      why = closedWhy;
    } else if (ok && lastAnswer != null) {
      final (code, err) = await lastAnswer!;
      ok = code != 0;
      why = err;
    }
  } catch (e) {
    if (grouped) {
      grouped = false;
      if (!m.isClosed) m.later('together', number: -1);
    }
    return (
      ok: false,
      error: '$e',
      created: const <Map<String, Object?>>[],
      normalized: checked.normalized,
      warnings: checked.warnings,
    );
  }
  if (engineAlive()) {
    for (final o in ops) {
      applyPanelUiOp(
        ws,
        m,
        op: o.op,
        layers: o.layers,
        at: o.at,
        value: o.value,
        file: o.file,
        name: o.name,
        word: o.word,
      );
    }
    // Always reread even on rollback so stale pre-rollback layer IDs never linger.
    ws.reread();
  }
  return (
    ok: ok,
    error: why,
    created: ok ? created : const <Map<String, Object?>>[],
    normalized: checked.normalized,
    warnings: checked.warnings,
  );
}
