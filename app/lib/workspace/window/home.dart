// The home screen: a sidebar, a preview of the chosen project, and a bento of every project.
// It is drawn flat, in the manner of a design tool's concept art: solid blocks, one outline width, very large type, and
// the tool's own marks (a bounding box with handles, a tag beside a cursor, a pen path) used as the decoration.
// A collage of those marks covers the whole window; the parts above it are opaque, so it shows wherever they leave room.
import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/io/host_platform.dart' show hostIsMacOS;
import 'package:motolii/skin/theme.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/disk.dart';
import 'package:motolii/storage/io/open_in_host.dart' show pickFolder;
import 'package:motolii/storage/project/project_files.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/overlays/action_hint_bar.dart'
    show ActionHintBar;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/gestures/ime_guard.dart'
    show ImeSafeDismissAction;
import 'package:motolii/widgets/primitives/picks.dart'
    show clickKeys, pickOnClick;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show shelvesFolder;
import 'package:motolii/workspace/state/document/project_session.dart';
import 'package:motolii/workspace/window/home_card.dart';
import 'package:motolii/workspace/window/home_collage.dart';
import 'package:motolii/workspace/window/home_grid.dart';
import 'package:motolii/workspace/window/home_hero.dart';
import 'package:motolii/workspace/window/crash_dialog.dart';
import 'package:motolii/workspace/window/home_project.dart';
import 'package:motolii/workspace/window/home_sidebar.dart';
import 'package:motolii/workspace/window/settings/settings_popover.dart';
import 'package:motolii/storage/media/picture_files.dart' show imageFile;

// A second press on the same project within this time opens it.
const _twice = Duration(milliseconds: 350);

class _ToggleHomeSettingsIntent extends Intent {
  const _ToggleHomeSettingsIntent();
}

class HomeWindow extends StatefulWidget {
  const HomeWindow({
    super.key,
    required this.folder,
    required this.lib,
    required this.open,
    required this.onOpen,
    required this.onExport,
    required this.onNew,
    this.onClose,
    this.lastProject,
    this.onFolder,
  });

  final String folder;
  final String lib;
  final String open;
  final void Function(String doc) onOpen;
  final void Function(List<String> docs) onExport;
  final VoidCallback onNew;
  final VoidCallback? onClose;
  final String? lastProject;
  final void Function(String folder)? onFolder;
  @override
  State<HomeWindow> createState() => HomeWindowState();
}

class HomeWindowState extends State<HomeWindow> {
  static var byName = false;
  static var listView = false;
  static final _factCache = <String, (ProjectFacts?, String?)>{};
  static final String _sharedPictures = makeTempFolder('motolii_thumbs_');
  List<HomeProject> _docs = const [];
  List<HomeProject> _samples = const [];
  String _find = '';
  final _picked = <String>{};
  String? _lead;
  bool _settings = false;

  void toggleSettings() => setState(() => _settings = !_settings);
  final _findText = TextEditingController();
  final _gridScroll = ScrollController();

  String? _selected;
  String? _pressed;
  var _pressedAt = DateTime(0);

  @override
  void initState() {
    super.initState();
    _findText.addListener(_found);
    _read();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) showCrashDialogIfNeeded(context);
    });
  }

  @override
  void didUpdateWidget(HomeWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.folder != widget.folder) {
      _selected = null;
      _picked.clear();
      _read();
    }
  }

  void _found() {
    if (_findText.text != _find) setState(() => _find = _findText.text);
  }

  @override
  void dispose() {
    _gridScroll.dispose();
    _findText.dispose();
    super.dispose();
  }

  static String _cacheKey(HomeProject p) =>
      '${p.path}|${p.changed.microsecondsSinceEpoch}|${p.bytes}';

  var _reads = 0;
  void _read() {
    final docs = <HomeProject>[], samples = <HomeProject>[], read = ++_reads;
    for (final f in projectFilesIn(widget.folder)) {
      docs.add(HomeProject(f.path, f.modified, f.size));
    }
    // Load newest projects' thumbnails first so the visible first screen populates immediately even at 500+ projects.
    docs.sort((a, b) => b.changed.compareTo(a.changed));
    for (final f in sampleProjectsIn('${shelvesFolder()}/samples')) {
      samples.add(HomeProject(f.path, f.modified, f.size));
    }
    // Hydrate any cached project/sample facts & thumbnails synchronously (0ms on Home reopen),
    // and queue uncached samples FIRST so the sidebar SAMPLES list is never blocked behind 100+ docs.
    final jobs = <(HomeProject, String, String)>[];
    void queueIfNeeded(HomeProject p, String png) {
      final k = _cacheKey(p);
      if (_factCache[k] case (final cachedFacts, final cachedPng)) {
        if (cachedPng == null || existsFile(cachedPng)) {
          p
            ..facts = cachedFacts
            ..picture = cachedPng;
          return;
        }
      }
      jobs.add((p, png, k));
    }

    for (final (i, s) in samples.indexed) {
      queueIfNeeded(s, '$_sharedPictures/$read-s$i.png');
    }
    for (final (i, d) in docs.indexed) {
      queueIfNeeded(d, '$_sharedPictures/$read-$i.png');
    }
    setState(() {
      _docs = docs;
      _samples = samples;
    });
    if (jobs.isNotEmpty) {
      unawaited(_loadFactsProgressively(read, jobs));
    }
  }

  Future<void> _loadFactsProgressively(
    int read,
    List<(HomeProject, String, String)> jobs,
  ) async {
    const chunkSize = 18;
    for (var start = 0; start < jobs.length; start += chunkSize) {
      if (!mounted || read != _reads) return;
      final end = math.min(start + chunkSize, jobs.length);
      final slice = jobs.sublist(start, end);
      final results = await savedProjectFactsBatch(widget.lib, [
        for (final (proj, png, _) in slice) (doc: proj.path, png: png),
      ]);
      if (!mounted || read != _reads) return;
      setState(() {
        for (var i = 0; i < slice.length && i < results.length; i++) {
          final (proj, png, key) = slice[i];
          final facts = results[i];
          final pic = facts != null && existsFile(png) ? png : null;
          _factCache[key] = (facts, pic);
          proj
            ..facts = facts
            ..picture = pic;
        }
      });
    }
  }

  void _openSample(HomeProject sample) {
    final copy = copySampleProject(widget.folder, sample);
    widget.onOpen(copy);
  }

  Future<void> _pickFolder() async {
    final folder = await pickFolder(prompt: 'Choose projects folder');
    if (folder != null && mounted) widget.onFolder?.call(folder);
  }

  void _duplicate(HomeProject d) {
    duplicateProject(widget.folder, d);
    _read();
  }

  Future<void> _trash(HomeProject d) async {
    if (!await trashProject(d)) return;
    if (mounted) _read();
  }

  void _choose(String path) {
    final now = DateTime.now();
    if (_pressed == path && now.difference(_pressedAt) < _twice) {
      _pressed = null;
      widget.onOpen(path);
      return;
    }
    _pressed = path;
    _pressedAt = now;
    setState(() => _selected = path);
  }

  List<HomeProject> _sorted() {
    final shown = [
      for (final d in _docs)
        if (d.name.toLowerCase().contains(_find.toLowerCase())) d,
    ];
    if (!byName) {
      shown.sort((a, b) => b.changed.compareTo(a.changed));
    } else {
      shown.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
    }
    return shown;
  }

  @override
  Widget build(BuildContext context) {
    final shown = _sorted();

    final sel = _selected ?? widget.lastProject;
    final hero =
        shown.where((d) => d.path == sel).firstOrNull ?? shown.firstOrNull;

    void tapProject(HomeProject d) {
      final k = clickKeys();
      if (!k.add && !k.span) {
        if (_picked.isNotEmpty) {
          setState(() {
            _picked.clear();
            _lead = d.path;
          });
        } else {
          _lead = d.path;
        }
        _choose(d.path);
        return;
      }
      final r = pickOnClick(
        now: _picked,
        lead: _lead,
        id: d.path,
        order: [for (final e in shown) e.path],
        add: k.add,
        span: k.span,
      );
      setState(() {
        _picked
          ..clear()
          ..addAll(r.picked);
        _lead = r.lead;
      });
    }

    Widget card(HomeProject d, int i) => HomeCard(
      d,
      index: i,
      open: d.path == widget.open,
      picked: _picked.contains(d.path),
      selected: d.path == hero?.path,
      onTap: () => tapProject(d),
      onOpen: () => widget.onOpen(d.path),
      onSelect: () => setState(() {
        if (!_picked.remove(d.path)) _picked.add(d.path);
      }),
      onExport: () => widget.onExport([d.path]),
      onDuplicate: () => _duplicate(d),
      onTrash: () => _trash(d),
    );

    final side = Shape.z(232), ground = Grey.g00;
    return Shortcuts(
      shortcuts: {
        const SingleActivator(LogicalKeyboardKey.escape): const DismissIntent(),
        SingleActivator(
          LogicalKeyboardKey.period,
          meta: hostIsMacOS,
          control: !hostIsMacOS,
        ): const DismissIntent(),
        SingleActivator(
          LogicalKeyboardKey.comma,
          meta: hostIsMacOS,
          control: !hostIsMacOS,
        ): const _ToggleHomeSettingsIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: ImeSafeDismissAction(() {
            if (_settings) {
              setState(() => _settings = false);
            } else if (_picked.isNotEmpty) {
              setState(() => _picked.clear());
            } else {
              widget.onClose?.call();
            }
          }),
          _ToggleHomeSettingsIntent: CallbackAction<_ToggleHomeSettingsIntent>(
            onInvoke: (_) {
              setState(() => _settings = !_settings);
              return null;
            },
          ),
        },
        child: ColoredBox(
          key: const ValueKey('ws-home'),
          color: ground,
          child: Stack(
            children: [
              Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: HomeCollage(
                      tones: homeTones(),
                      ink: Grey.g95,
                      ground: ground,
                      keep: Size(side, Shape.z(440)),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  SizedBox(
                    width: side,
                    child: HomeSidebar(
                      docs: _docs,
                      samples: _samples,
                      folder: widget.folder,
                      selected: hero?.path,
                      find: _findText,
                      onChoose: _choose,
                      onSample: _openSample,
                      onClose: widget.onClose,
                      settings: _settings,
                      onSettings: () => setState(() => _settings = !_settings),
                    ),
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) {
                        final pad = Shape.s(16), gap = Shape.s(10);
                        final sides = EdgeInsets.only(right: pad);
                        final heroTall = (box.maxHeight * .26)
                            .clamp(180.0, 260.0)
                            .roundToDouble();
                        final rowTall = ((box.maxWidth - pad) * .13)
                            .clamp(100.0, 160.0)
                            .roundToDouble();
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ColoredBox(
                              color: ground,
                              child: Padding(
                                padding: sides.copyWith(
                                  top: pad,
                                  bottom: Shape.s(10),
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    SizedBox(
                                      height: heroTall,
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Expanded(
                                            child: hero == null
                                                ? HomeEmpty(
                                                    searching: _find.isNotEmpty,
                                                    onClearSearch: () {
                                                      _findText.clear();
                                                      setState(
                                                        () => _find = '',
                                                      );
                                                    },
                                                  )
                                                : HomeHero(
                                                    d: hero,
                                                    index: shown.indexOf(hero),
                                                    note:
                                                        hero.path == widget.open
                                                        ? 'Open Now'
                                                        : hero.path ==
                                                              widget.lastProject
                                                        ? 'Last Opened'
                                                        : 'Preview',
                                                    action:
                                                        hero.path == widget.open
                                                        ? 'Continue Editing →'
                                                        : 'Open →',
                                                    onOpen: () => widget.onOpen(
                                                      hero.path,
                                                    ),
                                                  ),
                                          ),
                                          SizedBox(width: gap),
                                          SizedBox(
                                            width: Shape.z(160),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                Expanded(
                                                  child: HomeActionCard(
                                                    key: const ValueKey(
                                                      'home-new',
                                                    ),
                                                    glyph: AppGlyphs.plus,
                                                    label: 'New Project',
                                                    solid: true,
                                                    onTap: widget.onNew,
                                                  ),
                                                ),
                                                if (widget.onFolder !=
                                                    null) ...[
                                                  SizedBox(height: gap),
                                                  Expanded(
                                                    child: HomeActionCard(
                                                      key: const ValueKey(
                                                        'home-folder',
                                                      ),
                                                      glyph: AppGlyphs.folder,
                                                      label: 'Change Folder',
                                                      solid: false,
                                                      onTap: _pickFolder,
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    SizedBox(height: Shape.s(10)),
                                    HomeGridHeader(
                                      count: shown.length,
                                      byName: byName,
                                      listView: listView,
                                      picked: _picked.length,
                                      onByDate: () =>
                                          setState(() => byName = false),
                                      onByName: () =>
                                          setState(() => byName = true),
                                      onListView: (v) =>
                                          setState(() => listView = v),
                                      onExport: () =>
                                          widget.onExport([..._picked]),
                                      onUnpick: () => setState(_picked.clear),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Expanded(
                              child: RawScrollbar(
                                controller: _gridScroll,
                                child: listView
                                    ? ListView.builder(
                                        controller: _gridScroll,
                                        primary: false,
                                        padding: EdgeInsets.only(
                                          bottom: Shape.s(80),
                                        ),
                                        itemCount: shown.length,
                                        itemExtent: Shape.z(44),
                                        itemBuilder: (_, i) {
                                          final d = shown[i];
                                          final isSelected =
                                              d.path == hero?.path ||
                                              _picked.contains(d.path);
                                          return Padding(
                                            padding: sides.copyWith(
                                              bottom: Shape.s(4),
                                            ),
                                            child: Pressable(
                                              onTap: () => tapProject(d),
                                              builder: (_, hot) => Container(
                                                padding: EdgeInsets.symmetric(
                                                  horizontal: Shape.s(8),
                                                ),
                                                decoration: BoxDecoration(
                                                  color: isSelected
                                                      ? Grey.g20
                                                      : (hot
                                                            ? Grey.g13
                                                            : Grey.g07),
                                                  borderRadius: Shape.round(8),
                                                  border: Border.all(
                                                    color: isSelected
                                                        ? WindowTokens.accent
                                                        : Grey.g20,
                                                  ),
                                                ),
                                                child: Row(
                                                  children: [
                                                    ClipRRect(
                                                      borderRadius: Shape.round(
                                                        4,
                                                      ),
                                                      child: SizedBox(
                                                        width: Shape.z(44),
                                                        height: Shape.z(26),
                                                        child: d.picture != null
                                                            ? Image(
                                                                image: imageFile(
                                                                  d.picture!,
                                                                  cacheWidth:
                                                                      96,
                                                                ),
                                                                fit: BoxFit
                                                                    .cover,
                                                              )
                                                            : ColoredBox(
                                                                color: Grey.g13,
                                                              ),
                                                      ),
                                                    ),
                                                    SizedBox(
                                                      width: Shape.s(10),
                                                    ),
                                                    Expanded(
                                                      child: Text(
                                                        d.name,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style:
                                                            TextStyles.name(
                                                              Grey.g95,
                                                            ).copyWith(
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600,
                                                            ),
                                                      ),
                                                    ),
                                                    Text(
                                                      homeBytes(d.bytes),
                                                      style: TextStyles.micro(
                                                        Grey.g56,
                                                      ),
                                                    ),
                                                    SizedBox(
                                                      width: Shape.s(10),
                                                    ),
                                                    Pressable(
                                                      onTap: () =>
                                                          widget.onOpen(d.path),
                                                      builder: (_, hOpen) => Container(
                                                        height: Shape.z(24),
                                                        padding:
                                                            EdgeInsets.symmetric(
                                                              horizontal:
                                                                  Shape.s(6),
                                                            ),
                                                        alignment:
                                                            Alignment.center,
                                                        child: Text(
                                                          d.path == widget.open
                                                              ? 'Open'
                                                              : 'Open →',
                                                          style:
                                                              TextStyles.micro(
                                                                hOpen
                                                                    ? Grey.g100
                                                                    : WindowTokens
                                                                          .accentInk,
                                                              ).copyWith(
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                              ),
                                                        ),
                                                      ),
                                                    ),
                                                    SizedBox(width: Shape.s(6)),
                                                    HomeProjectMenu(
                                                      path: d.path,
                                                      open:
                                                          d.path == widget.open,
                                                      visible: true,
                                                      onOpen: () =>
                                                          widget.onOpen(d.path),
                                                      onSelect: () => setState(
                                                        () {
                                                          if (!_picked.remove(
                                                            d.path,
                                                          )) {
                                                            _picked.add(d.path);
                                                          }
                                                        },
                                                      ),
                                                      onExport: () => widget
                                                          .onExport([d.path]),
                                                      onDuplicate: () =>
                                                          _duplicate(d),
                                                      onTrash: () => _trash(d),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      )
                                    : ListView.builder(
                                        controller: _gridScroll,
                                        primary: false,
                                        padding: EdgeInsets.only(
                                          bottom: Shape.s(80),
                                        ),
                                        itemCount: (shown.length + 5) ~/ 6,
                                        itemBuilder: (_, blockIdx) {
                                          final start = blockIdx * 6;
                                          final end = math.min(
                                            start + 6,
                                            shown.length,
                                          );
                                          final slice = [
                                            for (var i = start; i < end; i++)
                                              card(shown[i], i),
                                          ];
                                          return Padding(
                                            padding: sides,
                                            child: homeBentoBlock(
                                              slice,
                                              blockIdx,
                                              rowTall,
                                              gap,
                                            ),
                                          );
                                        },
                                      ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
              if (_settings)
                Positioned.fill(
                  child: Shortcuts(
                    shortcuts: {
                      const SingleActivator(LogicalKeyboardKey.escape):
                          const DismissIntent(),
                      SingleActivator(
                        LogicalKeyboardKey.period,
                        meta: hostIsMacOS,
                        control: !hostIsMacOS,
                      ): const DismissIntent(),
                    },
                    child: Actions(
                      actions: {
                        DismissIntent: ImeSafeDismissAction(
                          () => setState(() => _settings = false),
                        ),
                      },
                      child: FocusScope(
                        autofocus: true,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: ExcludeFocus(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () =>
                                      setState(() => _settings = false),
                                  child: ColoredBox(
                                    color: Grey.g00.withValues(alpha: .45),
                                  ),
                                ),
                              ),
                            ),
                            Center(
                              child: HomeSettingsPopover(
                                folder: widget.folder,
                                onFolder: widget.onFolder != null
                                    ? _pickFolder
                                    : null,
                                onSkin: (name) =>
                                    setState(() => ColorTheme.wear(name)),
                                onClose: () =>
                                    setState(() => _settings = false),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              const Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ActionHintBar(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
