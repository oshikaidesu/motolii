// The content of each settings page: only real, wired settings built on Motolii's naked_ui controls.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/layer_colors.dart' show labelColor;
import 'package:motolii/skin/theme.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/host_platform.dart' show userHomeFolder;
import 'package:motolii/storage/io/open_in_host.dart' show openFolderInHost;
import 'package:motolii/storage/media/guide_translator.dart'
    show supportedAppLanguages;
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;
import 'package:motolii/storage/io/window_shade.dart' show syncWindowShade;
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart' show Chip, Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart';
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/primitives/list_select.dart';
import 'package:motolii/widgets/primitives/number_field.dart';
import 'package:motolii/workspace/commands/keymap.dart'
    show Keymap, commandTitle, keyLabel, primaryModLabel;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/window/window_zoom.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/workspace.dart' show WorkspaceState;
import 'package:motolii/workspace/window/home_sidebar.dart' show folderName;
import 'package:motolii/workspace/window/settings/settings_popover.dart'
    show SettingsPage;
import 'package:motolii/workspace/window/settings/workers_settings_page.dart'
    show WorkersSettingsView;

/// Builds the sections for the given settings [page].
/// [onChanged] triggers a rebuild in the popover when a persisted value changes.
List<Widget> settingsPageSections({
  required BuildContext context,
  required SettingsPage page,
  required String folder,
  required VoidCallback? onFolder,
  required void Function(String?) onSkin,
  required VoidCallback onChanged,
}) {
  Widget toggleRow(
    String title, {
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onToggle,
  }) => _SettingsRow(
    title: title,
    subtitle: subtitle,
    trailing: Forms.worn.onOff(
      context,
      SwitchSpec(on: value, onChanged: onToggle),
    ),
  );

  Widget selectRow(
    String title, {
    String? subtitle,
    required String value,
    required List<(String, String)> options,
    required ValueChanged<String> onSelected,
    double width = 176,
  }) {
    final shown =
        options.where((o) => o.$1 == value).map((o) => o.$2).firstOrNull ??
        options.firstOrNull?.$2 ??
        '';
    return _SettingsRow(
      title: title,
      subtitle: subtitle,
      trailing: SizedBox(
        width: Shape.z(width),
        child: ListSelect<String>(
          value: value,
          options: options,
          onChanged: onSelected,
          itemHeight: Shape.z(24),
          minWidth: Shape.z(width),
          builder: (_, st, _) => Container(
            height: Shape.z(26),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
            decoration: BoxDecoration(
              color: st.isHovered || st.isOpen
                  ? WindowTokens.raised
                  : WindowTokens.well,
              borderRadius: Shape.round(WindowTokens.radius),
              border: Border.all(
                color: st.isOpen ? Grey.g63 : WindowTokens.line,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    shown,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.name(Grey.g91),
                  ),
                ),
                DisclosureTriangle(open: true, hot: st.isOpen),
              ],
            ),
          ),
        ),
      ),
    );
  }

  return switch (page) {
    SettingsPage.appearance => [
      _SettingsSection(
        title: 'Theme',
        children: [
          toggleRow(
            'Dark Mode',
            value: !Grey.light,
            onToggle: (v) {
              Grey.shade.value = v ? Shade.dark : Shade.light;
              syncWindowShade(Grey.light);
              onChanged();
              ColorTheme.rebuildTree();
            },
          ),
          toggleRow(
            'Custom Card Faceplates',
            subtitle:
                'Allow custom effect card skins (off = uniform Motolii UI)',
            value: ColorTheme.customCardSkins.value,
            onToggle: (v) {
              ColorTheme.setCustomCardSkins(v);
              onChanged();
              ColorTheme.rebuildTree();
            },
          ),
          selectRow(
            'Skin',
            value: ColorTheme.skin ?? '',
            options: [
              ('', 'Default'),
              for (final s in ColorTheme.skinNames()) (s, s),
            ],
            onSelected: (v) {
              onSkin(v.isEmpty ? null : v);
              onChanged();
            },
          ),
        ],
      ),
      SizedBox(height: Shape.s(14)),
      _SettingsSection(
        title: 'Display',
        children: [
          ValueListenableBuilder<double>(
            valueListenable: WindowZoom.value,
            builder: (_, zoom, _) {
              final defaultPct = (WindowZoom.usual * 100).round();
              return _SettingsRow(
                title: 'UI Zoom',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: Shape.z(56),
                      child: NumberField(
                        value: () => WindowZoom.value.value * 100,
                        text: (v, _) => '${v.round()}',
                        unit: (_, _) => '%',
                        style: TextStyles.value(Grey.g95),
                        perPx: 1 / 3,
                        step: 1,
                        min: 50,
                        max: 200,
                        reach: (to, _) => to.clamp(50.0, 200.0),
                        parse: (s) =>
                            double.tryParse(s.replaceAll('%', '').trim()),
                        onChange: (v) => WindowZoom.set(v / 100, keep: false),
                        onDrop: () => WindowZoom.set(WindowZoom.value.value),
                        onType: (v) => WindowZoom.set(v / 100),
                        onReset: () => WindowZoom.set(WindowZoom.usual),
                      ),
                    ),
                    SizedBox(width: Shape.s(6)),
                    _SmallButton(
                      key: const ValueKey('settings-zoom-down'),
                      label: '−',
                      tip: 'Zoom out',
                      onTap: zoom > 0.501
                          ? () => WindowZoom.set(zoom - .05)
                          : null,
                    ),
                    SizedBox(width: Shape.s(4)),
                    _SmallButton(
                      key: const ValueKey('settings-zoom-up'),
                      label: '+',
                      tip: 'Zoom in',
                      onTap: zoom < 1.999
                          ? () => WindowZoom.set(zoom + .05)
                          : null,
                    ),
                    SizedBox(width: Shape.s(6)),
                    Pressable(
                      key: const ValueKey('settings-zoom-reset'),
                      tip: 'Reset UI zoom to default ($defaultPct%)',
                      onTap: () => WindowZoom.set(WindowZoom.usual),
                      builder: (_, hot) => Text(
                        'Reset',
                        style: TextStyles.micro(
                          hot ? Grey.g95 : WindowTokens.accentInk,
                        ).bold,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    ],
    SettingsPage.workspace => [
      _SettingsSection(
        title: 'Startup',
        children: [
          selectRow(
            'On Launch',
            subtitle: 'Skip the Home screen to jump straight into editing',
            value: WindowFile.startupAction,
            options: const [
              ('home', 'Show Home'),
              ('last', 'Open Last Project'),
              ('new', 'New Project'),
            ],
            onSelected: (v) {
              WindowFile.startupAction = v;
              onChanged();
            },
          ),
        ],
      ),
      SizedBox(height: Shape.s(14)),
      _SettingsSection(
        title: 'Language',
        children: [
          Padding(
            padding: EdgeInsets.all(Shape.s(10)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: Shape.s(5),
                  runSpacing: Shape.s(5),
                  children: [
                    for (final (code, label) in supportedAppLanguages)
                      Chip(
                        key: ValueKey('settings-lang-$code'),
                        label: label,
                        on: (WindowFile.language ?? 'auto') == code,
                        onTap: () {
                          WindowFile.language = code;
                          onChanged();
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
          toggleRow(
            'Auto-translate Guides',
            subtitle: 'Translate effect and expression guides offline when written in another language',
            value: WindowFile.autoTranslate,
            onToggle: (v) {
              WindowFile.autoTranslate = v;
              onChanged();
            },
          ),
        ],
      ),
      SizedBox(height: Shape.s(14)),
      _SettingsSection(
        title: 'Timeline & Playback',
        children: [
          toggleRow(
            'Snap to Grid',
            subtitle:
                'Off by default — hold $primaryModLabel while dragging to snap',
            value: (WindowFile.get('SnapTimeline') ?? 'false') == 'true',
            onToggle: (v) {
              timeline_service.setTimelineSnap(v);
              onChanged();
            },
          ),
          toggleRow(
            'Follow Playhead',
            subtitle: 'Page the timeline along as playback advances',
            value: (WindowFile.get('FollowPlayhead') ?? 'true') == 'true',
            onToggle: (v) {
              WindowFile.set('FollowPlayhead', '$v');
              onChanged();
            },
          ),
          toggleRow(
            'Loop Playback',
            value: (WindowFile.get('PlaybackLoop') ?? 'true') == 'true',
            onToggle: (v) {
              WindowFile.set('PlaybackLoop', '$v');
              WorkspaceScope.maybeRead(context)?.requests
                  .requestTimeline('loopSync');
              onChanged();
            },
          ),
        ],
      ),
      SizedBox(height: Shape.s(14)),
      _SettingsSection(
        title: 'Storage',
        children: [
          _SettingsRow(
            title: 'Projects Folder',
            subtitle: folderName(folder),
            trailing: onFolder == null
                ? null
                : Pressable(
                    key: const ValueKey('settings-projects-folder'),
                    onTap: onFolder,
                    builder: (_, hot) => Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: Shape.s(10),
                        vertical: Shape.s(5),
                      ),
                      decoration: BoxDecoration(
                        color: hot ? WindowTokens.raised : WindowTokens.well,
                        borderRadius: Shape.round(WindowTokens.radius),
                        border: Border.all(color: WindowTokens.line),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Glyph(
                            AppGlyphs.folder,
                            size: Shape.z(12),
                            color: hot ? Grey.g95 : Grey.g63,
                          ),
                          SizedBox(width: Shape.s(6)),
                          Text(
                            'Change…',
                            style: TextStyles.name(hot ? Grey.g95 : Grey.g76),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
      SizedBox(height: Shape.s(14)),
      _SettingsSection(
        title: 'Label Colors',
        children: [
          Padding(
            padding: EdgeInsets.all(Shape.s(10)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: Shape.s(6),
                  runSpacing: Shape.s(6),
                  children: [
                    for (var k = 0; k < 16; k++)
                      () {
                        final bg = labelColor(k);
                        final ink = bg.computeLuminance() > 0.45
                            ? DarkGrey.g07
                            : DarkGrey.g95;
                        return Container(
                          width: Shape.z(24),
                          height: Shape.z(24),
                          decoration: BoxDecoration(
                            color: bg,
                            borderRadius: Shape.round(5),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '${k + 1}',
                            style: TextStyles.micro(ink).bold,
                          ),
                        );
                      }(),
                  ],
                ),
                SizedBox(height: Shape.s(8)),
                Text(
                  'Skins can override these via Label1–Label16.',
                  style: TextStyles.micro(Grey.g56),
                ),
              ],
            ),
          ),
        ],
      ),
    ],
    SettingsPage.projectDefaults => () {
      final fps = int.tryParse(WindowFile.get('DefaultFrameRate') ?? '') ?? 30;
      String fmtFrames(int f) {
        final sec = f / (fps > 0 ? fps : 30);
        final secStr = (sec - sec.round()).abs() < 0.05
            ? '${sec.round()} s'
            : '${sec.toStringAsFixed(1)} s';
        return '$f frames ($secStr at $fps fps)';
      }

      return [
        _SettingsSection(
          title: 'New Project Defaults',
          children: [
            selectRow(
              'Frame Size',
              value:
                  '${WindowFile.get('DefaultWidth') ?? '1920'}x${WindowFile.get('DefaultHeight') ?? '1080'}',
              options: const [
                ('1920x1080', '1920 × 1080 (Full HD)'),
                ('3840x2160', '3840 × 2160 (4K)'),
                ('1280x720', '1280 × 720 (HD)'),
                ('1080x1080', '1080 × 1080 (Square)'),
                ('1080x1920', '1080 × 1920 (Vertical)'),
              ],
              onSelected: (v) {
                final parts = v.split('x');
                if (parts.length == 2) {
                  WindowFile.set('DefaultWidth', parts[0]);
                  WindowFile.set('DefaultHeight', parts[1]);
                  onChanged();
                }
              },
            ),
            selectRow(
              'Frame Rate',
              value: WindowFile.get('DefaultFrameRate') ?? '30',
              options: const [
                ('24', '24 fps (Film)'),
                ('25', '25 fps (PAL)'),
                ('30', '30 fps'),
                ('50', '50 fps'),
                ('60', '60 fps'),
              ],
              onSelected: (v) {
                WindowFile.set('DefaultFrameRate', v);
                onChanged();
              },
            ),
            selectRow(
              'Duration',
              value: WindowFile.get('DefaultDuration') ?? '240',
              options: [
                for (final f in const [60, 120, 240, 300, 600, 900])
                  ('$f', fmtFrames(f)),
              ],
              onSelected: (v) {
                WindowFile.set('DefaultDuration', v);
                onChanged();
              },
            ),
          ],
        ),
      ];
    }(),
    SettingsPage.workers => [const WorkersSettingsView()],
    SettingsPage.keyboard => _keyboardSections(context),
  };
}

List<Widget> _keyboardSections(BuildContext context) {
  final loaded =
      context.findAncestorStateOfType<WorkspaceState>()?.keymap ??
      Keymap.load();
  // Group multiple key bindings for the same command onto a single readable row.
  final byCmd = <String, List<String>>{};
  for (final (activator, cmd) in loaded.pairs) {
    final label = keyLabel(activator);
    final list = byCmd.putIfAbsent(cmd, () => <String>[]);
    if (!list.contains(label)) list.add(label);
  }
  final cfgFolder = '$userHomeFolder/.motolii';
  return [
    _SettingsSection(
      title: 'Shortcuts',
      children: [
        for (final entry in byCmd.entries)
          _SettingsRow(
            title: commandTitle(entry.key),
            dense: true,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, k) in entry.value.indexed) ...[
                  if (i > 0) SizedBox(width: Shape.s(4)),
                  Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(6),
                      vertical: Shape.s(3),
                    ),
                    decoration: BoxDecoration(
                      color: WindowTokens.well,
                      borderRadius: Shape.round(WindowTokens.chipRadius),
                      border: Border.all(color: WindowTokens.line),
                    ),
                    child: Text(k, style: TextStyles.value(Grey.g76)),
                  ),
                ],
              ],
            ),
          ),
      ],
    ),
    SizedBox(height: Shape.s(10)),
    Padding(
      padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Overrides: $cfgFolder/keybindings.json',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.micro(Grey.g56),
            ),
          ),
          SizedBox(width: Shape.s(8)),
          Pressable(
            tip: 'Open ~/.motolii folder',
            onTap: () => openFolderInHost(cfgFolder),
            builder: (_, hot) => Text(
              'Open Folder',
              style: TextStyles.micro(hot ? Grey.g95 : WindowTokens.accentInk)
                  .bold,
            ),
          ),
        ],
      ),
    ),
  ];
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: EdgeInsets.only(left: Shape.s(4), bottom: Shape.s(6)),
        child: Text(title, style: TextStyles.label(Grey.g56).bold),
      ),
      Container(
        decoration: BoxDecoration(
          color: WindowTokens.card,
          borderRadius: Shape.round(8),
          border: Border.all(color: WindowTokens.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) Container(height: 1, color: WindowTokens.line),
              children[i],
            ],
          ],
        ),
      ),
    ],
  );
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.title,
    this.subtitle,
    this.trailing,
    this.dense = false,
  });
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool dense;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: Shape.s(12),
      vertical: Shape.s(dense ? 6 : 9),
    ),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.name(Grey.g91, 12, FontWeight.w500),
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                SizedBox(height: Shape.s(3)),
                Text(
                  subtitle!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(Grey.g56),
                ),
              ],
            ],
          ),
        ),
        if (trailing case final w?) ...[SizedBox(width: Shape.s(10)), w],
      ],
    ),
  );
}

class _SmallButton extends StatelessWidget {
  const _SmallButton({
    super.key,
    required this.label,
    required this.onTap,
    this.tip = '',
  });
  final String label;
  final VoidCallback? onTap;
  final String tip;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: onTap == null ? 0.35 : 1.0,
    child: Pressable(
      tip: tip,
      onTap: onTap,
      builder: (_, hot) => Container(
        width: Shape.z(22),
        height: Shape.z(22),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: hot ? WindowTokens.raised : WindowTokens.well,
          borderRadius: Shape.round(WindowTokens.chipRadius),
          border: Border.all(color: WindowTokens.line),
        ),
        child: Text(
          label,
          style: TextStyles.name(
            hot ? Grey.g95 : Grey.g76,
            13,
            FontWeight.w700,
          ),
        ),
      ),
    ),
  );
}
