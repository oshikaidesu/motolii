// The sidebar of the home screen: a wordmark, a search, a list of recent projects, and a folder badge at the bottom.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/host_platform.dart' show homeFolder;
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable;
import 'package:motolii/widgets/primitives/search_field.dart';
import 'package:motolii/workspace/window/home_project.dart';
import 'package:motolii/storage/media/picture_files.dart' show imageFile;

class HomeSidebar extends StatelessWidget {
  const HomeSidebar({
    super.key,
    required this.docs,
    this.samples = const [],
    required this.folder,
    required this.selected,
    required this.find,
    required this.onChoose,
    this.onSample,
    this.onClose,
    required this.settings,
    required this.onSettings,
  });
  final List<HomeProject> docs;
  final List<HomeProject> samples;
  final String folder;
  final String? selected;
  final TextEditingController find;
  final void Function(String path) onChoose;
  final void Function(HomeProject sample)? onSample;
  final VoidCallback? onClose;
  final bool settings;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final recent = [...docs]..sort((a, b) => b.changed.compareTo(a.changed));
    final bytes = docs.fold(0, (sum, d) => sum + d.bytes);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        Shape.s(14),
        Shape.s(16),
        Shape.s(10),
        Shape.s(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(width: Shape.s(8)),
              Container(
                width: Shape.z(22),
                height: Shape.z(22),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: WindowTokens.accent,
                  borderRadius: Shape.round(7),
                ),
                child: Text(
                  'M',
                  style: TextStyles.name(
                    WindowTokens.onAccent,
                    13,
                    FontWeight.w900,
                  ),
                ),
              ),
              SizedBox(width: Shape.s(8)),
              Text(
                'Motolii',
                style: TextStyles.name(
                  Grey.g95,
                  16,
                  FontWeight.w800,
                ).copyWith(letterSpacing: -.5),
              ),
              const Spacer(),
              IconPress(
                (c) => Glyph(AppGlyphs.gear, size: Shape.z(14), color: c),
                key: const ValueKey('home-settings'),
                tip: 'Settings',
                onTap: onSettings,
                size: Shape.z(24),
                ink: settings ? WindowTokens.accent : Grey.g56,
              ),
              if (onClose case final close?) ...[
                SizedBox(width: Shape.s(4)),
                IconPress(
                  (c) => Glyph(AppGlyphs.close, size: Shape.z(12), color: c),
                  key: const ValueKey('home-close'),
                  tip: 'Close',
                  onTap: close,
                  size: Shape.z(24),
                  ink: Grey.g56,
                ),
              ],
            ],
          ),
          SizedBox(height: Shape.s(24)),
          SizedBox(
            height: Shape.z(34),
            child: ShelfSearchField(controller: find, hint: 'Search projects'),
          ),
          SizedBox(height: Shape.s(28)),
          Expanded(
            child: ValueListenableBuilder<TextEditingValue>(
              valueListenable: find,
              builder: (_, val, _) {
                final q = val.text.trim().toLowerCase();
                final shownSamples = q.isEmpty
                    ? samples
                    : [
                        for (final s in samples)
                          if (sampleTitle(s).toLowerCase().contains(q) ||
                              s.name.toLowerCase().contains(q))
                            s,
                      ];
                final shownRecent = q.isEmpty
                    ? recent
                    : [
                        for (final d in recent)
                          if (d.name.toLowerCase().contains(q)) d,
                      ];
                return ListView(
                  padding: EdgeInsets.zero,
                  children: [
                    if (shownSamples.isNotEmpty) ...[
                      Padding(
                        padding: EdgeInsets.only(left: Shape.s(8)),
                        child: Text(
                          'Samples',
                          style: TextStyles.label(Grey.g56).bold,
                        ),
                      ),
                      SizedBox(height: Shape.s(8)),
                      for (final s in shownSamples)
                        HomeSidebarItem(
                          key: ValueKey('home-sample-${s.name}'),
                          d: s,
                          title: sampleTitle(s),
                          subtitle: 'Sample · click to copy',
                          selected: false,
                          onTap: () => onSample?.call(s),
                        ),
                      SizedBox(height: Shape.s(18)),
                    ],
                    if (shownRecent.isNotEmpty) ...[
                      Padding(
                        padding: EdgeInsets.only(left: Shape.s(8)),
                        child: Text(
                          'Recent',
                          style: TextStyles.label(Grey.g56).bold,
                        ),
                      ),
                      SizedBox(height: Shape.s(8)),
                      for (final d in shownRecent.take(6))
                        HomeSidebarItem(
                          d: d,
                          selected: d.path == selected,
                          onTap: () => onChoose(d.path),
                        ),
                    ],
                  ],
                );
              },
            ),
          ),
          // On a solid block, so it reads over the collage.
          Container(
            padding: EdgeInsets.all(Shape.s(10)),
            decoration: BoxDecoration(
              color: Grey.g07,
              borderRadius: Shape.round(12),
            ),
            child: Row(
              children: [
                Glyph(AppGlyphs.folder, size: Shape.z(14), color: Grey.g76),
                SizedBox(width: Shape.s(10)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        folderName(folder),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.label(Grey.g91),
                      ),
                      SizedBox(height: Shape.s(4)),
                      Text(
                        '${docs.length} ${docs.length == 1 ? 'project' : 'projects'} · ${homeBytes(bytes)}',
                        style: TextStyles.micro(Grey.g63),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A recent project in the sidebar. The chosen one is drawn inverted: dark words on a light block.
class HomeSidebarItem extends StatelessWidget {
  const HomeSidebarItem({
    super.key,
    required this.d,
    required this.selected,
    required this.onTap,
    this.title,
    this.subtitle,
  });
  final HomeProject d;
  final bool selected;
  final VoidCallback onTap;
  final String? title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (context, hot) => AnimatedContainer(
      duration: Motion.dur,
      padding: EdgeInsets.all(Shape.s(8)),
      decoration: BoxDecoration(
        color: selected
            ? Grey.g20
            : hot
            ? Grey.g13
            : Grey.g00,
        borderRadius: Shape.round(10),
      ),
      child: Row(
        children: [
          Container(
            width: Shape.z(44),
            height: Shape.z(28),
            decoration: BoxDecoration(
              color: Grey.g13,
              borderRadius: Shape.round(5),
            ),
            clipBehavior: Clip.antiAlias,
            child: d.picture != null
                ? Image(image: imageFile(d.picture!), fit: BoxFit.cover)
                : null,
          ),
          SizedBox(width: Shape.s(10)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title ?? d.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.name(
                    selected
                        ? Grey.g100
                        : hot
                        ? Grey.g95
                        : Grey.g76,
                    11,
                    selected ? FontWeight.w700 : null,
                  ),
                ),
                SizedBox(height: Shape.s(4)),
                Text(
                  subtitle ?? homeAge(d.changed),
                  style: TextStyles.micro(selected ? Grey.g63 : Grey.g56),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// Shortens a folder path by replacing the home directory with ~.
String folderName(String folder) {
  final home = homeFolder;
  return home != null && folder.startsWith(home)
      ? '~${folder.substring(home.length)}'
      : folder;
}
