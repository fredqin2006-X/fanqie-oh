// One category inventory and existing controls, with a flat mobile shell.
// Windows retains the archive/classic panels from Wenku8_Flutter ebcd7f1.

import 'package:flutter/cupertino.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart' show Theme, Divider;

import '../services/app_style_tokens.dart';
import '../services/drama_feature_preferences.dart';
import '../services/desktop_platform.dart' show isWindowsDesktop;
import '../widgets/home/home_design.dart';
import '../widgets/settings/classic_settings_icons.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/settings/settings_scroll_anchor.dart';
import '../widgets/settings/settings_presentation.dart';

import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/wenku/wenku_ui.dart';

/// Grouping for settings home sections (mobile cards and desktop sidebar).
enum SettingsCategoryGroup { experience, dataAndExtensions, system }

/// Named subsection rendered inside a [SettingsCategoryPage].
class SettingsCategorySection {
  final String? title;
  final List<SettingsItem> items;

  const SettingsCategorySection({this.title, required this.items});
}

/// PiliPlus-style settings category entry (shown on the settings home page).
class SettingsCategory {
  /// Stable identifier for widget keys, icon lookups, archive codes and
  /// desktop selection preservation across locale switches. Falls back to
  /// [title] when omitted.
  final String? id;
  final IconData icon;
  final String title;
  final String subtitle;
  final SettingsCategoryGroup group;
  final List<SettingsItem> items;

  /// Optional structured subsections inside the category page.
  final List<SettingsCategorySection> sections;

  /// 行会随全局偏好增删的分类（如外观的 OLED）用 builder：分类页每次重建
  /// 都重新生成行，否则主题切到深色后 OLED 行要退出重进才能看到。
  final List<SettingsItem> Function(BuildContext context)? itemsBuilder;

  /// Optional dynamic subsection builder for categories whose sections or rows
  /// react to live preferences (theme, drama toggle, etc.).
  final List<SettingsCategorySection> Function(BuildContext context)?
  sectionsBuilder;

  /// When set, tapping the category opens [pageBuilder] directly instead of
  /// the generic category page (e.g. the About entry jumps straight to the
  /// About page).
  final WidgetBuilder? pageBuilder;

  /// Optional current value shown on the trailing side (e.g. version or live
  /// summary). It sits next to the chevron, leaving [subtitle] free for the
  /// description on every presentation.
  final String? value;

  /// Optional live trailing value builder for settings home rows.
  final Widget Function(BuildContext context)? valueBuilder;

  /// Optional banner rendered above the first subsection inside the category
  /// page (e.g. an experimental-feature notice).
  final WidgetBuilder? bannerBuilder;

  /// Additional search keywords matched against the category entry itself.
  final List<String> keywords;

  const SettingsCategory({
    this.id,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.group = SettingsCategoryGroup.experience,
    this.items = const [],
    this.sections = const [],
    this.itemsBuilder,
    this.sectionsBuilder,
    this.pageBuilder,
    this.value,
    this.valueBuilder,
    this.bannerBuilder,
    this.keywords = const [],
  });

  String get stableId => id ?? title;

  /// Resolves the category's subsections (excluding empty subsections).
  List<SettingsCategorySection> resolveSections(BuildContext context) {
    final built = sectionsBuilder?.call(context);
    if (built != null) {
      return built.where((s) => s.items.isNotEmpty).toList(growable: false);
    }
    if (sections.isNotEmpty) {
      return sections.where((s) => s.items.isNotEmpty).toList(growable: false);
    }
    final resolvedItems = itemsBuilder?.call(context) ?? items;
    if (resolvedItems.isEmpty) return const [];
    return [SettingsCategorySection(items: resolvedItems)];
  }

  /// Resolves all visible items across subsections for search indexing.
  List<SettingsItem> resolveItems(BuildContext context) => [
    for (final section in resolveSections(context)) ...section.items,
  ];
}

/// One row inside a settings category page.
class SettingsItem {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget Function(BuildContext context)? trailingBuilder;
  final void Function(BuildContext context, StateSetter setState)? onTap;

  /// Full-width custom row (e.g. an upstream `GlassSettingMenu`). When set,
  /// the standard icon/title/trailing fields are ignored.
  final Widget Function(BuildContext context)? rowBuilder;

  /// Whether the row is interactive. Disabled rows render dimmed and ignore
  /// taps without removing the underlying callback.
  final bool enabled;

  /// Extra search terms (synonyms, sub-options, platform capabilities).
  final List<String> keywords;

  const SettingsItem({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.trailingBuilder,
    this.onTap,
    this.rowBuilder,
    this.enabled = true,
    this.keywords = const [],
  });
}

/// Archive address shown under a category title. fqapp category names are its
/// own; the upstream `SYSTEM / ...` vocabulary is kept for the ported chrome.
String settingsCategoryCode(String title) => switch (title) {
  'appearance' || '外观设置' || '外观与显示' => 'SYSTEM / APPEARANCE',
  'reading' || '阅读设置' => 'SYSTEM / READING',
  'media' || '听书设置' || '听书与短剧' => 'SYSTEM / AUDIO & DRAMA',
  '短剧设置' => 'SYSTEM / DRAMA',
  'general' || '功能设置' || '通用与安全' => 'SYSTEM / GENERAL',
  'data' || '数据管理' || '数据与同步' => 'SYSTEM / DATA & SYNC',
  '同步设置' => 'SYSTEM / SYNC',
  'extensions' || '书源与扩展' => 'SYSTEM / EXTENSIONS',
  '核心库' => 'SYSTEM / CORE LIBRARY',
  '书源插件' => 'SYSTEM / PLUGINS',
  'Legado 书源' => 'SYSTEM / LEGADO SOURCES',
  'network' || '网络设置' || '网络与服务' => 'SYSTEM / NETWORK',
  'about' || '关于' => 'SYSTEM / ABOUT',
  _ => 'SYSTEM / SETTINGS',
};

/// Category rows retain their callbacks and use the selected presentation.
class SettingsCategoryPage extends StatefulWidget {
  final String title;
  final List<SettingsItem> items;
  final List<SettingsCategorySection> sections;

  /// 固定行 items 之外的可选来源：每次 build 重新生成，响应主题 / 墨水屏等
  /// 全局偏好变化（OLED 行会随深色外观出现或消失）。
  final List<SettingsItem> Function(BuildContext context)? itemsBuilder;

  /// 可选分段来源：每次 build 重新生成各小节与行。
  final List<SettingsCategorySection> Function(BuildContext context)?
  sectionsBuilder;

  final WidgetBuilder? bannerBuilder;
  final String? code;
  final String? highlightedTitle;

  const SettingsCategoryPage({
    super.key,
    required this.title,
    this.items = const [],
    this.sections = const [],
    this.itemsBuilder,
    this.sectionsBuilder,
    this.bannerBuilder,
    this.code,
    this.highlightedTitle,
  });

  @override
  State<SettingsCategoryPage> createState() => _SettingsCategoryPageState();
}

class _SettingsCategoryPageState extends State<SettingsCategoryPage> {
  final _scroll = ScrollController();
  late final _anchor = SettingsScrollAnchor(_scroll);
  final _listKey = GlobalKey();
  String? _highlighted;
  Animation<double>? _entryAnimation;

  @override
  void initState() {
    super.initState();
    _highlighted = widget.highlightedTitle;
    if (_highlighted != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final animation = ModalRoute.of(context)?.animation;
        if (animation != null && !animation.isCompleted) {
          _entryAnimation = animation;
          animation.addStatusListener(_onEntryAnimation);
        } else {
          _revealItem();
        }
      });
    }
  }

  void _onEntryAnimation(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _entryAnimation?.removeStatusListener(_onEntryAnimation);
    // Wait for the route and the dismissed search keyboard to finish layout.
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealItem());
  }

  void _revealItem() {
    if (!mounted || !_scroll.hasClients) return;
    final target = _anchor
        .keyFor(_highlighted!)
        .currentContext
        ?.findRenderObject();
    if (target is! RenderBox || !target.attached) return;
    final viewport = RenderAbstractViewport.maybeOf(target);
    if (viewport == null) return;
    final inset = !isWindowsDesktop || AppStyleTokens.of(context).isClassic
        ? 12.0
        : archiveChromeInset(context) + 12;
    final position = _scroll.position;
    _scroll.jumpTo(
      (viewport.getOffsetToReveal(target, 0).offset - inset).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  @override
  void dispose() {
    _entryAnimation?.removeStatusListener(_onEntryAnimation);
    _anchor.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: DramaFeaturePreferences.visibility,
    builder: (context, enabled, _) => _buildPage(context, enabled),
  );

  List<SettingsCategorySection> _resolveSections(BuildContext context) {
    final built = widget.sectionsBuilder?.call(context);
    if (built != null) {
      return built.where((s) => s.items.isNotEmpty).toList(growable: false);
    }
    if (widget.sections.isNotEmpty) {
      return widget.sections
          .where((s) => s.items.isNotEmpty)
          .toList(growable: false);
    }
    final items = widget.itemsBuilder?.call(context) ?? widget.items;
    if (items.isEmpty) return const [];
    return [SettingsCategorySection(items: items)];
  }

  Widget _buildSectionTitle(
    BuildContext context,
    String title, {
    required bool first,
    required bool archive,
  }) {
    final palette = HomePalette.of(context);
    if (archive) {
      return Padding(
        padding: EdgeInsets.fromLTRB(4, first ? 2 : 18, 4, 8),
        child: Text(
          title,
          style: TextStyle(
            fontSize: 12,
            height: 1.3,
            letterSpacing: 0.6,
            fontWeight: FontWeight.w600,
            color: palette.muted,
          ),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(4, first ? 2 : 16, 4, 6),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12,
          height: 1.3,
          fontWeight: FontWeight.w600,
          color: palette.muted,
        ),
      ),
    );
  }

  Widget _buildPage(BuildContext context, bool dramaEnabled) {
    _anchor.track(AppStyleTokens.of(context).style);
    if (!dramaEnabled && widget.title == '短剧设置') {
      return SettingsScaffold(
        title: widget.title,
        showBack: Navigator.of(context).canPop(),
        body: const SizedBox.shrink(),
      );
    }
    final sections = _resolveSections(context);
    if (!isWindowsDesktop) {
      final tokens = AppStyleTokens.of(context);
      final classic = tokens.isClassic;
      final archive = tokens.isArchive;
      final page = SettingsPresentation(
        child: Builder(
          builder: (context) {
            final safe = MediaQuery.paddingOf(context);
            final palette = HomePalette.of(context);
            return SettingsScaffold(
              title: widget.title,
              showBack: Navigator.of(context).canPop(),
              body: ListView(
                key: _listKey,
                controller: _scroll,
                padding: EdgeInsets.fromLTRB(
                  16 + safe.left,
                  12,
                  16 + safe.right,
                  24 + safe.bottom,
                ),
                children: [
                  if (widget.bannerBuilder != null) ...[
                    widget.bannerBuilder!(context),
                    const SizedBox(height: 12),
                  ],
                  for (var s = 0; s < sections.length; s++) ...[
                    if (sections[s].title != null)
                      _buildSectionTitle(
                        context,
                        sections[s].title!,
                        first: s == 0,
                        archive: archive,
                      )
                    else if (s > 0)
                      const SizedBox(height: 14),
                    if (classic)
                      SettingsGroupCard(
                        children: [
                          for (final item in sections[s].items)
                            _buildItem(item, context),
                        ],
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (
                            var index = 0;
                            index < sections[s].items.length;
                            index++
                          ) ...[
                            if (index > 0)
                              Divider(
                                height: 0,
                                thickness: 0,
                                indent: 48,
                                color: palette.line,
                              ),
                            _buildItem(sections[s].items[index], context),
                          ],
                        ],
                      ),
                  ],
                ],
              ),
            );
          },
        ),
      );
      return classic ? page : WenkuScope(entrance: false, child: page);
    }
    if (AppStyleTokens.of(context).isClassic) {
      return SettingsScaffold(
        title: widget.title,
        showBack: Navigator.of(context).canPop(),
        body: ListView(
          key: _listKey,
          controller: _scroll,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          children: [
            if (widget.bannerBuilder != null) ...[
              widget.bannerBuilder!(context),
              const SizedBox(height: 12),
            ],
            for (var s = 0; s < sections.length; s++) ...[
              if (sections[s].title != null)
                _buildSectionTitle(
                  context,
                  sections[s].title!,
                  first: s == 0,
                  archive: false,
                )
              else if (s > 0)
                const SizedBox(height: 14),
              SettingsGroupCard(
                children: [
                  for (final item in sections[s].items)
                    _buildItem(item, context),
                ],
              ),
            ],
          ],
        ),
      );
    }
    return SettingsArchivePage(
      title: widget.title,
      code: widget.code ?? settingsCategoryCode(widget.title),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            key: _listKey,
            controller: _scroll,
            padding: featurePadding(context).add(
              EdgeInsets.only(
                left: MediaQuery.paddingOf(context).left,
                right: MediaQuery.paddingOf(context).right,
              ),
            ),
            children: [
              if (widget.bannerBuilder != null) ...[
                widget.bannerBuilder!(context),
                const SizedBox(height: 14),
              ],
              for (var s = 0; s < sections.length; s++) ...[
                if (sections[s].title != null)
                  _buildSectionTitle(
                    context,
                    sections[s].title!,
                    first: s == 0,
                    archive: true,
                  )
                else if (s > 0)
                  const SizedBox(height: 16),
                SettingsPanel(
                  children: [
                    for (final item in sections[s].items)
                      _buildItem(item, context),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildItem(SettingsItem item, BuildContext context) {
    final row = _buildRow(item, context);
    final highlight = isWindowsDesktop
        ? Theme.of(context).colorScheme.primary
        : HomePalette.of(context).accentText;
    return Container(
      key: _anchor.keyFor(item.title),
      decoration: BoxDecoration(
        color: item.title == _highlighted
            ? highlight.withValues(alpha: .14)
            : null,
        borderRadius: BorderRadius.circular(isWindowsDesktop ? 10 : 8),
        border: item.title == _highlighted
            ? Border.all(color: highlight)
            : null,
      ),
      child: row,
    );
  }

  Widget _buildRow(SettingsItem item, BuildContext context) {
    final rowBuilder = item.rowBuilder;
    if (rowBuilder != null) {
      final built = rowBuilder(context);
      return item.enabled
          ? built
          : Semantics(
              enabled: false,
              child: IgnorePointer(child: Opacity(opacity: 0.45, child: built)),
            );
    }
    final trailing = item.trailingBuilder?.call(context) ?? item.trailing;
    final Widget row;
    if (!isWindowsDesktop || AppStyleTokens.of(context).isClassic) {
      row = SettingsRow(
        icon: isWindowsDesktop
            ? classicSettingsIcon(item.title, item.icon)
            : settingsPresentationIcon(item.title, item.icon),
        iconTile: AppStyleTokens.of(context).isClassic,
        title: item.title,
        subtitle: !isWindowsDesktop && item.title == '主题风格'
            ? null
            : item.subtitle,
        trailing: trailing,
        onTap: !item.enabled || item.onTap == null
            ? null
            : () {
                if (!isWindowsDesktop &&
                    !AppStyleTokens.of(context).isClassic) {
                  AppHaptics.play(context, HapticCue.action);
                }
                item.onTap!(context, setState);
              },
      );
    } else {
      row = SettingsLinkRow(
        icon: item.icon,
        title: item.title,
        subtitle: item.subtitle,
        trailing: trailing,
        onTap: !item.enabled || item.onTap == null
            ? null
            : () => item.onTap!(context, setState),
      );
    }
    if (item.enabled) return row;
    return Semantics(
      enabled: false,
      child: IgnorePointer(child: Opacity(opacity: 0.45, child: row)),
    );
  }
}

/// Upstream settings rows use Cupertino glyphs; the home page maps fqapp
/// category icons here so category entries and their rows share a vocabulary.
abstract final class SettingsCategoryIcons {
  static const appearance = CupertinoIcons.paintbrush;
  static const reading = CupertinoIcons.book;
  static const listening = CupertinoIcons.waveform;
  static const drama = CupertinoIcons.play_rectangle;
  static const bossKey = CupertinoIcons.eye_slash;
  static const data = CupertinoIcons.folder;
  static const service = CupertinoIcons.wifi;
  static const about = CupertinoIcons.info;
}
