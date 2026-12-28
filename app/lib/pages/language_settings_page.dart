import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/app_locale_service.dart';

class LanguageSettingsPage extends StatelessWidget {
  const LanguageSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.languagePageTitle)),
      body: ValueListenableBuilder<AppLocalePreference>(
        valueListenable: AppLocaleService.instance.preference,
        builder: (context, selected, _) {
          final currentL10n = AppLocalizations.of(context);
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                currentL10n.languageSectionTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Card(
                child: Column(
                  children: [
                    _LocaleOptionTile(
                      optionKey: const ValueKey('locale-option-zh'),
                      title: currentL10n.languageSimplifiedChinese,
                      subtitle: currentL10n.languageSimplifiedChineseDesc,
                      selected: selected == AppLocalePreference.zhCN,
                      onTap: () => _select(context, AppLocalePreference.zhCN),
                    ),
                    const Divider(height: 1),
                    _LocaleOptionTile(
                      optionKey: const ValueKey('locale-option-zh-tw'),
                      title: currentL10n.languageTraditionalChinese,
                      subtitle: currentL10n.languageTraditionalChineseDesc,
                      selected: selected == AppLocalePreference.zhTW,
                      onTap: () => _select(context, AppLocalePreference.zhTW),
                    ),
                    const Divider(height: 1),
                    _LocaleOptionTile(
                      optionKey: const ValueKey('locale-option-en'),
                      title: currentL10n.languageEnglish,
                      subtitle: currentL10n.languageEnglishDesc,
                      selected: selected == AppLocalePreference.enUS,
                      onTap: () => _select(context, AppLocalePreference.enUS),
                    ),
                    const Divider(height: 1),
                    _LocaleOptionTile(
                      optionKey: const ValueKey('locale-option-system'),
                      title: currentL10n.languageFollowSystem,
                      subtitle: currentL10n.languageFollowSystemDesc,
                      selected: selected == AppLocalePreference.system,
                      onTap: () => _select(context, AppLocalePreference.system),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        currentL10n.languagePreviewTitle,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${currentL10n.appTitle} · ${currentL10n.navHome} / '
                        '${currentL10n.navBookshelf} / ${currentL10n.navMine}',
                        key: const ValueKey('locale-preview-summary'),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        currentL10n.languageCoverageNotice,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _select(BuildContext context, AppLocalePreference preference) {
    unawaited(AppLocaleService.instance.select(preference));
    final l10n = AppLocalizations.of(context);
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(l10n.languageSavedToast)));
  }
}

class _LocaleOptionTile extends StatelessWidget {
  const _LocaleOptionTile({
    required this.optionKey,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final Key optionKey;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    key: optionKey,
    title: Text(title),
    subtitle: Text(subtitle),
    trailing: selected
        ? Icon(Icons.check_circle, color: Theme.of(context).colorScheme.primary)
        : const Icon(Icons.radio_button_unchecked),
    onTap: onTap,
  );
}
