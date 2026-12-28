// Ported from Wenku8_Flutter@ebcd7f1, lib/pages.dart:_readerBottomControls /
// _readerAction and lib/reader_chrome.dart. The dock uses the reader's common
// four-column tools; progress scrubs within the current chapter.
// fqapp's listening/video controls remain separate, above this dock.
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../services/reader_preferences.dart';
import '../../services/reader_menu_settings.dart';
import '../wenku/wenku_ui.dart';
import 'reader_chapter_progress.dart';
import 'reader_chrome.dart';
import 'reader_theme.dart';

class ReaderControls extends StatelessWidget {
  const ReaderControls({
    super.key,
    required this.preferences,
    required this.chapterIndex,
    required this.chapterTitle,
    required this.fraction,
    required this.animation,
    required this.previewing,
    required this.onPrevious,
    required this.onNext,
    required this.onPreview,
    required this.onCommitted,
    required this.onPreviewChanged,
    required this.onDirectory,
    required this.onBookmarks,
    required this.onAppearance,
    required this.onOperations,
    required this.onFind,
    required this.onNight,
    this.onAi,
    this.aiLabel = 'AI 校对',
    this.onSearch,
    this.onAutoTurn,
    this.onReplace,
    this.onListen,
    this.onSettings,
    this.autoTurnActive = false,
    this.menuSettings = const ReaderMenuSettings(),
    this.onToolSelected,
    this.fractionListenable,
    this.fractionOf,
    this.fractionEnabled,
  });

  final ReaderPreferences preferences;
  final int chapterIndex;
  final String chapterTitle;
  final double? fraction;
  final Animation<double> animation;
  final bool previewing;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final ValueChanged<double> onPreview;
  final ValueChanged<double> onCommitted;
  final ValueChanged<bool> onPreviewChanged;
  final VoidCallback onDirectory;
  final VoidCallback onBookmarks;
  final VoidCallback onAppearance;
  final VoidCallback onOperations;
  final VoidCallback? onFind;
  final VoidCallback onNight;
  final VoidCallback? onAi;
  final String aiLabel;
  final VoidCallback? onSearch, onAutoTurn, onReplace, onListen, onSettings;
  final bool autoTurnActive;
  final ReaderMenuSettings menuSettings;
  final ValueChanged<ReaderBottomTool>? onToolSelected;
  final Listenable? fractionListenable;
  final double? Function()? fractionOf;
  final ValueListenable<bool>? fractionEnabled;

  VoidCallback? _toolCallback(ReaderBottomTool tool) {
    if (tool == ReaderBottomTool.readAloud && onListen == null) return null;
    if (onToolSelected case final dispatch?) return () => dispatch(tool);
    return switch (tool) {
      ReaderBottomTool.catalog => onDirectory,
      ReaderBottomTool.readAloud => onListen,
      ReaderBottomTool.interfaceSettings ||
      ReaderBottomTool.pageTurning => onAppearance,
      ReaderBottomTool.more ||
      ReaderBottomTool.floating => onSettings ?? onOperations,
      ReaderBottomTool.content => onReplace,
      ReaderBottomTool.scroll => onAutoTurn,
      ReaderBottomTool.ai => onAi,
      ReaderBottomTool.characters => null,
    };
  }

  (String, IconData) _toolPresentation(ReaderBottomTool tool) => switch (tool) {
    ReaderBottomTool.catalog => (
      'reader-catalogue-entry',
      CupertinoIcons.list_bullet,
    ),
    ReaderBottomTool.readAloud => (
      'reader-dock-listen-entry',
      CupertinoIcons.headphones,
    ),
    ReaderBottomTool.interfaceSettings => (
      'reader-settings',
      CupertinoIcons.textformat,
    ),
    ReaderBottomTool.more => (
      'reader-more-settings-entry',
      CupertinoIcons.settings,
    ),
    ReaderBottomTool.pageTurning => (
      'reader-page-turning-entry',
      CupertinoIcons.book,
    ),
    ReaderBottomTool.content => (
      'reader-content-entry',
      CupertinoIcons.doc_text,
    ),
    ReaderBottomTool.floating => (
      'reader-floating-entry',
      CupertinoIcons.square_stack_3d_up,
    ),
    ReaderBottomTool.characters => (
      'reader-characters-entry',
      CupertinoIcons.person_2,
    ),
    ReaderBottomTool.scroll => (
      'reader-auto-turn-entry',
      CupertinoIcons.play_circle,
    ),
    ReaderBottomTool.ai => (
      'reader-ai-settings-entry',
      CupertinoIcons.sparkles,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final preset = preferences.themePreset;
    final dockAnimation = animation.drive(
      CurveTween(curve: const Interval(0, .90)),
    );
    final progressAnimation = animation.drive(
      CurveTween(curve: const Interval(.10, 1)),
    );
    return Theme(
      data: preset.theme(Theme.of(context)),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.only(bottom: 6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ReaderChromeLayer(
                    animation: progressAnimation,
                    interactionThreshold: 0,
                    maintainSize: true,
                    slide: const Offset(0, 1.28),
                    curve: WenkuMotion.settle,
                    scaleFrom: .90,
                    clip: false,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: DockLayout.widthFor(5) - 32,
                      ),
                      child: ReaderChapterProgress(
                        key: ValueKey((
                          'reader-chapter-progress',
                          chapterIndex,
                        )),
                        preset: preset,
                        fraction: fraction,
                        chapterLabel: chapterTitle,
                        onPreview: onPreview,
                        onCommitted: onCommitted,
                        onPreviewChanged: onPreviewChanged,
                        onPrevious: onPrevious,
                        onNext: onNext,
                        fractionListenable: fractionListenable,
                        fractionOf: fractionOf,
                        fractionEnabled: fractionEnabled,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Visibility(
                    visible: !previewing,
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: ReaderChromeLayer(
                      animation: dockAnimation,
                      interactionThreshold: 0,
                      maintainSize: true,
                      slide: const Offset(0, 1),
                      curve: WenkuMotion.settle,
                      scaleFrom: .96,
                      clip: false,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: DockLayout.widthFor(6),
                        ),
                        child: LiquidGlass(
                          key: const ValueKey('reader-liquid-dock'),
                          radius: 24,
                          thickness: 16,
                          tintColor: preset.paletteOf(context).panelColor,
                          padding: const EdgeInsets.symmetric(
                            horizontal: DockLayout.horizontalInset,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                key: const ValueKey('reader-dock-shortcuts'),
                                children: [
                                  _DockAction(
                                    key: const ValueKey(
                                      'reader-full-search-entry',
                                    ),
                                    icon: CupertinoIcons.search,
                                    label: '搜索',
                                    onPressed: onSearch ?? onFind,
                                  ),
                                  _DockAction(
                                    key: const ValueKey(
                                      'reader-classic-auto-entry',
                                    ),
                                    icon: autoTurnActive
                                        ? CupertinoIcons.pause_circle
                                        : CupertinoIcons.play_circle,
                                    label: '自动',
                                    onPressed: onAutoTurn,
                                  ),
                                  _DockAction(
                                    key: const ValueKey('reader-replace-entry'),
                                    icon: CupertinoIcons.arrow_2_squarepath,
                                    label: '替换',
                                    onPressed: onReplace,
                                  ),
                                  _DockAction(
                                    key: const ValueKey('reader-ai'),
                                    icon: CupertinoIcons.sparkles,
                                    label: aiLabel,
                                    onPressed: onAi,
                                  ),
                                ],
                              ),
                              for (
                                var start = 0;
                                start < menuSettings.bottomTools.length;
                                start += 4
                              )
                                Row(
                                  key: ValueKey(
                                    'reader-dock-tools-${start ~/ 4}',
                                  ),
                                  children: [
                                    for (final tool
                                        in menuSettings.bottomTools
                                            .skip(start)
                                            .take(4))
                                      _DockAction(
                                        key: ValueKey(
                                          _toolPresentation(tool).$1,
                                        ),
                                        icon: _toolPresentation(tool).$2,
                                        label: tool.label,
                                        onPressed: _toolCallback(tool),
                                      ),
                                    for (
                                      var empty = menuSettings.bottomTools
                                          .skip(start)
                                          .take(4)
                                          .length;
                                      empty < 4;
                                      empty++
                                    )
                                      const Expanded(child: SizedBox.shrink()),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DockAction extends StatelessWidget {
  const _DockAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      child: JellyTapSurface(
        onTap: onPressed,
        child: SizedBox(
          height: DockLayout.heightOf(context),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ArchiveIcon(
                  icon,
                  size: DockLayout.iconSize,
                  color: onPressed == null
                      ? Theme.of(context).disabledColor
                      : null,
                ),
                const SizedBox(height: DockLayout.labelGap),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: DockLayout.labelFontSize,
                        color: onPressed == null
                            ? Theme.of(context).disabledColor
                            : null,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
