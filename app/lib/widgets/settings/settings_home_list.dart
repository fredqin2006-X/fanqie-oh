import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../l10n/app_localizations.dart';
import '../../pages/settings_category_page.dart';
import '../../services/app_locale_service.dart';
import '../../services/app_theme_style.dart';
import '../home/home_design.dart';
import 'settings_presentation.dart';
import 'settings_widgets.dart';

/// The phone home and desktop sidebar search the same visible category rows.
class SettingsHomeList extends StatelessWidget {
  const SettingsHomeList({
    super.key,
    required this.categories,
    required this.search,
    required this.onSearchChanged,
    required this.onOpen,
    this.selectedTitle,
    this.selectedId,
  });

  final List<SettingsCategory> categories;
  final TextEditingController search;
  final ValueChanged<String> onSearchChanged;
  final void Function(SettingsCategory category, String? itemTitle) onOpen;
  final String? selectedTitle;
  final String? selectedId;

  bool _isSelected(SettingsCategory category) {
    if (selectedId != null) return category.stableId == selectedId;
    return category.title == selectedTitle;
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final polished = SettingsPresentation.of(context);
    final query = search.text.trim().toLowerCase();
    final results = <(SettingsCategory, SettingsItem?)>[];
    if (query.isNotEmpty) {
      for (final category in categories) {
        if (category.pageBuilder != null) {
          if (_matches(
            category.title,
            category.subtitle,
            category.keywords,
            query,
          )) {
            results.add((category, null));
          }
        } else {
          final items = category.resolveItems(context);
          var matchedItem = false;
          for (final item in items) {
            if (_matches(item.title, item.subtitle, item.keywords, query)) {
              results.add((category, item));
              matchedItem = true;
            }
          }
          if (!matchedItem &&
              _matches(
                category.title,
                category.subtitle,
                category.keywords,
                query,
              )) {
            results.add((category, null));
          }
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: polished
              ? const EdgeInsets.fromLTRB(16, 8, 16, 12)
              : const EdgeInsets.fromLTRB(12, 12, 12, 10),
          child: TextField(
            key: const ValueKey('settings-search'),
            controller: search,
            onChanged: onSearchChanged,
            textInputAction: TextInputAction.search,
            style: TextStyle(
              fontSize: polished ? 15 : 13.5,
              height: polished ? 1.3 : null,
              color: palette.ink,
            ),
            decoration: polished
                ? _polishedSearchDecoration(palette)
                : _desktopSearchDecoration(palette),
          ),
        ),
        Expanded(
          child: query.isNotEmpty && results.isEmpty
              ? Center(
                  child: Text(
                    '未找到匹配的设置项',
                    style: TextStyle(color: palette.muted),
                  ),
                )
              : polished
              ? _buildMobileList(context, palette, query, results)
              : _buildDesktopList(context, palette, query, results),
        ),
      ],
    );
  }

  InputDecoration _polishedSearchDecoration(HomePalette palette) {
    final radius = switch (palette.style) {
      AppThemeStyle.classic => 24.0,
      AppThemeStyle.minimal => 16.0,
      AppThemeStyle.study => 12.0,
      AppThemeStyle.archive => 4.0,
    };
    final baseBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(radius),
      borderSide: BorderSide(
        color: palette.line,
        width: palette.eink ? 1.0 : 0.6,
      ),
    );
    final focusColor = palette.eink
        ? Colors.black
        : palette.isArchive
        ? palette.ink.withValues(alpha: 0.7)
        : palette.accentText.withValues(alpha: 0.6);
    return InputDecoration(
      hintText: '搜索设置项...',
      hintStyle: TextStyle(fontSize: 15, color: palette.muted),
      isDense: true,
      prefixIcon: Padding(
        padding: EdgeInsets.only(
          left: palette.isArchive ? 14 : 16,
          right: palette.isArchive ? 10 : 12,
        ),
        child: Icon(LucideIcons.search, color: palette.muted, size: 20),
      ),
      prefixIconConstraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      suffixIcon: search.text.isEmpty
          ? null
          : IconButton(
              tooltip: '清空搜索',
              icon: Icon(LucideIcons.x, size: 18, color: palette.muted),
              onPressed: () {
                search.clear();
                onSearchChanged('');
              },
            ),
      suffixIconConstraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      filled: true,
      fillColor: palette.surface,
      contentPadding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      border: baseBorder,
      enabledBorder: baseBorder,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(
          color: focusColor,
          width: palette.eink ? 1.2 : 1.0,
        ),
      ),
    );
  }

  InputDecoration _desktopSearchDecoration(HomePalette palette) {
    final radius = switch (palette.style) {
      AppThemeStyle.classic => 12.0,
      AppThemeStyle.minimal => 14.0,
      AppThemeStyle.study => 10.0,
      AppThemeStyle.archive => 4.0,
    };
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(radius),
      borderSide: BorderSide(
        color: palette.line,
        width: palette.eink ? 1.0 : 0.6,
      ),
    );
    return InputDecoration(
      hintText: '搜索设置项...',
      hintStyle: TextStyle(fontSize: 13.5, color: palette.muted),
      isDense: true,
      prefixIcon: Icon(LucideIcons.search, color: palette.muted, size: 18),
      suffixIcon: search.text.isEmpty
          ? null
          : IconButton(
              tooltip: '清空搜索',
              icon: Icon(LucideIcons.x, size: 16, color: palette.muted),
              onPressed: () {
                search.clear();
                onSearchChanged('');
              },
            ),
      filled: true,
      fillColor: palette.surface,
      contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      border: border,
      enabledBorder: border,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(
          color: palette.eink
              ? Colors.black
              : palette.isArchive
              ? palette.ink.withValues(alpha: 0.7)
              : palette.accentText.withValues(alpha: 0.6),
          width: 1.0,
        ),
      ),
    );
  }

  Widget _buildMobileList(
    BuildContext context,
    HomePalette palette,
    String query,
    List<(SettingsCategory, SettingsItem?)> results,
  ) {
    if (palette.isArchive) {
      return _buildArchiveList(context, palette, query, results);
    }
    final isClassicStyle = palette.style == AppThemeStyle.classic;
    final dividerIndent = isClassicStyle
        ? SettingsGroupCard.dividerIndent
        : 48.0;
    final bottom = MediaQuery.paddingOf(context).bottom + 24;
    if (query.isNotEmpty) {
      return ListView(
        key: const ValueKey('search'),
        padding: EdgeInsets.fromLTRB(16, 4, 16, bottom),
        children: [
          SettingsGroupCard(
            indent: dividerIndent,
            children: [
              for (final (category, item) in results)
                SettingsCategoryRow(
                  category: category,
                  title: item?.title,
                  subtitle: item == null
                      ? category.subtitle
                      : '${category.title}${item.subtitle == null ? '' : ' · ${item.subtitle}'}',
                  showValue: false,
                  onTap: () => onOpen(category, item?.title),
                ),
            ],
          ),
        ],
      );
    }
    final groups = _groupCategories(categories);
    return ListView(
      key: const ValueKey('categories'),
      padding: EdgeInsets.fromLTRB(16, 4, 16, bottom),
      children: [
        for (var i = 0; i < groups.length; i++) ...[
          if (_groupLabel(context, groups[i].first.group) case final label?)
            Padding(
              padding: EdgeInsets.fromLTRB(6, i == 0 ? 2 : 16, 6, 6),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: palette.muted,
                ),
              ),
            )
          else if (i > 0)
            const SizedBox(height: 14),
          SettingsGroupCard(
            indent: dividerIndent,
            children: [
              for (final category in groups[i])
                SettingsCategoryRow(
                  key: ValueKey('settings-entry-${category.title}'),
                  category: category,
                  subtitle: isClassicStyle ? category.subtitle : null,
                  selected: _isSelected(category),
                  onTap: () => onOpen(category, null),
                ),
            ],
          ),
        ],
      ],
    );
  }

  /// 档案主题：温润纸面无大圆角外框，按分组小标题 + 发丝缩进线切分层级。
  Widget _buildArchiveList(
    BuildContext context,
    HomePalette palette,
    String query,
    List<(SettingsCategory, SettingsItem?)> results,
  ) {
    final bottom = MediaQuery.paddingOf(context).bottom + 24;
    if (query.isNotEmpty) {
      return ListView(
        key: const ValueKey('search'),
        padding: EdgeInsets.only(top: 4, bottom: bottom),
        children: [
          for (var i = 0; i < results.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 48,
                endIndent: 16,
                color: palette.line,
              ),
            SettingsCategoryRow(
              category: results[i].$1,
              title: results[i].$2?.title,
              subtitle: results[i].$2 == null
                  ? results[i].$1.subtitle
                  : '${results[i].$1.title}${results[i].$2!.subtitle == null ? '' : ' · ${results[i].$2!.subtitle}'}',
              showValue: false,
              onTap: () => onOpen(results[i].$1, results[i].$2?.title),
            ),
          ],
        ],
      );
    }
    final groups = _groupCategories(categories);
    return ListView(
      key: const ValueKey('categories'),
      padding: EdgeInsets.only(top: 4, bottom: bottom),
      children: [
        for (var g = 0; g < groups.length; g++) ...[
          if (_groupLabel(context, groups[g].first.group) case final label?)
            Padding(
              padding: EdgeInsets.fromLTRB(16, g == 0 ? 4 : 18, 16, 4),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.3,
                  letterSpacing: 0.6,
                  color: palette.muted,
                ),
              ),
            )
          else if (g > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Divider(height: 1, color: palette.line),
            ),
          for (var i = 0; i < groups[g].length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: 48,
                endIndent: 16,
                color: palette.line,
              ),
            SettingsCategoryRow(
              key: ValueKey('settings-entry-${groups[g][i].title}'),
              category: groups[g][i],
              selected: _isSelected(groups[g][i]),
              onTap: () => onOpen(groups[g][i], null),
            ),
          ],
        ],
      ],
    );
  }

  static List<List<SettingsCategory>> _groupCategories(
    List<SettingsCategory> categories,
  ) {
    final groups = <List<SettingsCategory>>[];
    for (final category in categories) {
      if (groups.isEmpty || groups.last.first.group != category.group) {
        groups.add([category]);
      } else {
        groups.last.add(category);
      }
    }
    return groups;
  }

  static String? _groupLabel(
    BuildContext context,
    SettingsCategoryGroup group,
  ) {
    final l10n = AppLocalizations.of(context);
    return switch (group) {
      SettingsCategoryGroup.experience => l10n.settingsGroupPreferences,
      SettingsCategoryGroup.dataAndExtensions =>
        l10n.settingsGroupDataAndExtensions,
      SettingsCategoryGroup.system => null,
    };
  }

  Widget _buildDesktopList(
    BuildContext context,
    HomePalette palette,
    String query,
    List<(SettingsCategory, SettingsItem?)> results,
  ) {
    final groups = _groupCategories(categories);
    return ListView(
      key: ValueKey(query.isEmpty ? 'categories' : 'search'),
      padding: EdgeInsets.fromLTRB(
        12,
        2,
        12,
        MediaQuery.paddingOf(context).bottom + 16,
      ),
      children: [
        if (query.isEmpty)
          for (var g = 0; g < groups.length; g++) ...[
            if (_groupLabel(context, groups[g].first.group) case final label?)
              Padding(
                padding: EdgeInsets.fromLTRB(10, g == 0 ? 4 : 14, 10, 4),
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.3,
                    letterSpacing: palette.isArchive ? 0.6 : 0.2,
                    fontWeight: FontWeight.w600,
                    color: palette.muted,
                  ),
                ),
              )
            else if (g > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Divider(height: 1, thickness: 0.6, color: palette.line),
              ),
            for (final category in groups[g])
              SettingsCategoryRow(
                key: ValueKey('settings-entry-${category.title}'),
                category: category,
                selected: _isSelected(category),
                onTap: () => onOpen(category, null),
              ),
          ]
        else
          for (final (category, item) in results)
            SettingsCategoryRow(
              category: category,
              title: item?.title,
              subtitle: item == null
                  ? category.subtitle
                  : '${category.title}${item.subtitle == null ? '' : ' · ${item.subtitle}'}',
              showValue: false,
              onTap: () => onOpen(category, item?.title),
            ),
      ],
    );
  }

  static bool _matches(
    String title,
    String? subtitle,
    List<String> keywords,
    String query,
  ) {
    final locale = AppLocaleService.instance;
    if (locale.matchesQuery(title, query)) return true;
    if (subtitle != null && locale.matchesQuery(subtitle, query)) return true;
    for (final keyword in keywords) {
      if (locale.matchesQuery(keyword, query)) return true;
    }
    return false;
  }
}

class SettingsCategoryRow extends StatelessWidget {
  const SettingsCategoryRow({
    super.key,
    required this.category,
    required this.onTap,
    this.title,
    this.subtitle,
    this.selected = false,
    this.showValue = true,
  });

  final SettingsCategory category;
  final VoidCallback onTap;
  final String? title;
  final String? subtitle;
  final bool selected;
  final bool showValue;

  IconData _resolvedIcon() => settingsPresentationIcon(
    category.id ?? category.title,
    settingsPresentationIcon(category.title, category.icon),
  );

  Widget? _buildValueWidget(BuildContext context, HomePalette palette) {
    if (!showValue || title != null) return null;
    if (category.valueBuilder case final builder?) {
      return DefaultTextStyle.merge(
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: palette.muted),
        child: builder(context),
      );
    }
    if (category.value case final text? when text.isNotEmpty) {
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: palette.muted),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final polished = SettingsPresentation.of(context);
    if (polished) {
      return _buildPolishedRow(context, palette);
    }
    return _buildDesktopRow(context, palette);
  }

  Widget _buildDesktopRow(BuildContext context, HomePalette palette) {
    final radius = BorderRadius.circular(switch (palette.style) {
      AppThemeStyle.classic => 10.0,
      AppThemeStyle.minimal => 12.0,
      AppThemeStyle.study => 10.0,
      AppThemeStyle.archive => 4.0,
    });
    final selectedBg = palette.isArchive ? palette.soft : palette.surface;
    final selectedColor = palette.eink
        ? palette.ink
        : palette.isArchive
        ? palette.ink
        : palette.accentText;
    final valueWidget = _buildValueWidget(context, palette);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected ? selectedBg : Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: selected
              ? BorderSide(color: palette.line, width: palette.eink ? 1 : 0.6)
              : BorderSide.none,
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          splashColor: palette.accentText.withValues(alpha: 0.08),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: subtitle == null ? 42 : 54),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Icon(
                    _resolvedIcon(),
                    size: 18,
                    color: selected ? selectedColor : palette.muted,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title ?? category.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.ink,
                            fontSize: 14,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: palette.muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (valueWidget != null) ...[
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 84),
                      child: valueWidget,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPolishedRow(BuildContext context, HomePalette palette) {
    if (palette.style == AppThemeStyle.classic) {
      return _buildClassicRow(context, palette);
    }
    final valueWidget = _buildValueWidget(context, palette);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: palette.accentText.withValues(alpha: .08),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: subtitle == null ? 52 : 64),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: subtitle == null ? 14 : 12,
            ),
            child: Row(
              children: [
                Icon(
                  _resolvedIcon(),
                  size: 20,
                  color: palette.eink ? palette.ink : palette.muted,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title ?? category.title,
                        style: TextStyle(
                          color: palette.ink,
                          fontSize: 15,
                          height: 1.3,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: palette.muted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (valueWidget != null) ...[
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 112),
                    child: valueWidget,
                  ),
                ],
                const SizedBox(width: 8),
                Icon(
                  LucideIcons.chevron_right,
                  size: 18,
                  color: palette.eink
                      ? palette.ink
                      : palette.muted.withValues(alpha: 0.65),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 经典主题设置行：与经典二级页 `SettingsRow(iconTile: true)` 同款的
  /// 40dp soft 图标砖 + 强调色图标 + w600 标题 + 精简单行副标题 + 可选状态值。
  Widget _buildClassicRow(BuildContext context, HomePalette palette) {
    final valueWidget = _buildValueWidget(context, palette);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: palette.accentText.withValues(alpha: .08),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: subtitle == null ? 54 : 60),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: palette.soft,
                    borderRadius: BorderRadius.circular(10),
                    border: palette.eink
                        ? Border.all(color: Colors.black, width: 0.6)
                        : null,
                  ),
                  child: Icon(
                    _resolvedIcon(),
                    size: 19,
                    color: palette.eink ? palette.ink : palette.accentText,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title ?? category.title,
                        style: TextStyle(
                          color: palette.ink,
                          fontSize: 15,
                          height: 1.3,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: title == null ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.35,
                            color: palette.muted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (valueWidget != null) ...[
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 104),
                    child: valueWidget,
                  ),
                ],
                const SizedBox(width: 6),
                Icon(LucideIcons.chevron_right, size: 18, color: palette.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
