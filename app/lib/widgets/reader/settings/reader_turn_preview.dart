import 'dart:async';

import 'package:flutter/material.dart';

import '../../../services/app_theme.dart';
import '../../../services/reader_background_textures.dart';
import '../../../services/reader_preferences.dart';
import '../../../services/theme_package.dart';
import '../reader_custom_background.dart';
import '../reader_page_ripple.dart';
import '../reader_theme.dart';
import '../reader_turn_motion.dart';
import 'reader_settings_widgets.dart';

/// A local two-page sample. It never receives a book or a progress callback.
class ReaderTurnPreview extends StatelessWidget {
  const ReaderTurnPreview({
    super.key,
    required this.value,
    this.backgroundColor,
    this.textColor,
    this.eink = false,
    this.fontFamily,
  });

  final ReaderPreferences value;
  final Color? backgroundColor;
  final Color? textColor;
  final bool eink;
  final String? fontFamily;

  @override
  Widget build(BuildContext context) {
    if (value.pageMode != ReaderPageMode.paged ||
        (!value.pageTurnStyle.usesPageShader &&
            value.pageTurnStyle != ReaderPageTurnStyle.none &&
            !value.instantSwipeTurn)) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<bool>(
      valueListenable: einkModeNotifier,
      builder: (context, globalEink, _) {
        final colors = ThemeColors.of(context);
        final effectiveStyle = effectiveReaderTurnStyle(
          context,
          style: value.pageTurnStyle,
          eink: eink || globalEink || value.themePreset.isEink,
          instantSwipe: value.instantSwipeTurn,
        );
        return _ManualTurnPreview(
          // A new choice starts collapsed and releases the previous renderer.
          key: ValueKey(value.pageTurnStyle),
          value: value,
          effectiveStyle: effectiveStyle,
          // Global e-ink wins; otherwise the package owns production paper
          // colors even when its effective preset equals the saved enum.
          backgroundColor: globalEink
              ? Colors.white
              : colors?.background ?? backgroundColor,
          textColor: globalEink ? Colors.black : colors?.text ?? textColor,
          fontFamily: fontFamily,
        );
      },
    );
  }
}

class _ManualTurnPreview extends StatefulWidget {
  const _ManualTurnPreview({
    super.key,
    required this.value,
    required this.effectiveStyle,
    required this.backgroundColor,
    required this.textColor,
    required this.fontFamily,
  });

  final ReaderPreferences value;
  final ReaderPageTurnStyle effectiveStyle;
  final Color? backgroundColor;
  final Color? textColor;
  final String? fontFamily;

  @override
  State<_ManualTurnPreview> createState() => _ManualTurnPreviewState();
}

class _ManualTurnPreviewState extends State<_ManualTurnPreview>
    with WidgetsBindingObserver {
  bool _expanded = false;
  bool _playing = false;
  bool _secondPage = false;
  int _run = 0;

  bool get _disabled => !widget.effectiveStyle.usesPageShader;
  bool get _active =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(covariant _ManualTurnPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.effectiveStyle != widget.effectiveStyle ||
        oldWidget.backgroundColor != widget.backgroundColor ||
        oldWidget.textColor != widget.textColor ||
        oldWidget.value != widget.value) {
      // Policy and paper changes must release captured images immediately.
      _playing = false;
      _secondPage = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _expanded) {
      setState(() {
        _expanded = false;
        _playing = false;
        _secondPage = false;
      });
    }
  }

  void _play() {
    if (!_active) return;
    setState(() {
      _expanded = true;
      _secondPage = false;
      _playing = !_disabled;
      ++_run;
    });
  }

  void _finish() {
    if (!mounted || !_playing) return;
    setState(() {
      _playing = false;
      _secondPage = true;
    });
  }

  void _close() => setState(() {
    _expanded = false;
    _playing = false;
    _secondPage = false;
  });

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final description = switch (widget.value.pageTurnStyle) {
      ReaderPageTurnStyle.ink => '细碎墨边随翻页方向消散，文字从纸面逐渐显现。',
      ReaderPageTurnStyle.softWipe => '柔和直边扫过静止纸页，新一页文字清晰显现。',
      ReaderPageTurnStyle.cloud => '圆弧雾边随翻页方向散开，文字逐渐显现。',
      _ => null,
    };
    final foreground = Theme.of(context).colorScheme.onSurfaceVariant;
    final background =
        widget.backgroundColor ?? widget.value.effectiveBackgroundColor;
    final text = widget.textColor ?? widget.value.effectiveTextColor;
    final fallback = widget.value.themePreset.backgroundColor;
    final paperColor = Color.alphaBlend(background, fallback);
    Widget sample(bool second) => _TurnSamplePage(
      value: widget.value,
      second: second,
      backgroundColor: paperColor,
      textColor: text,
      showImage: widget.backgroundColor == null,
      fontFamily: widget.fontFamily,
    );

    return Padding(
      key: const ValueKey('reader-turn-preview'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (description != null)
            Text(
              description,
              key: const ValueKey('reader-turn-preview-description'),
              style: TextStyle(fontSize: 12, color: foreground),
            ),
          if (_disabled)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '当前已关闭翻页动效',
                key: const ValueKey('reader-turn-preview-disabled'),
                style: TextStyle(fontSize: 12, color: foreground),
              ),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ReaderSettingsChip(
                key: ValueKey(
                  _expanded
                      ? 'reader-turn-preview-replay'
                      : 'reader-turn-preview-open',
                ),
                label: _expanded ? '重播' : '预览翻页',
                selected: false,
                onTap: _playing ? null : _play,
              ),
              if (_expanded)
                ReaderSettingsChip(
                  key: const ValueKey('reader-turn-preview-close'),
                  label: '关闭预览',
                  selected: false,
                  onTap: _close,
                ),
            ],
          ),
          if (_expanded) ...[
            const SizedBox(height: 10),
            Semantics(
              container: true,
              label: '翻页效果样例，第 ${_secondPage ? 2 : 1} 页，共 2 页',
              child: ExcludeSemantics(
                child: LayoutBuilder(
                  builder: (context, constraints) => ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      key: const ValueKey('reader-turn-preview-paper'),
                      height: (constraints.maxWidth * .7).clamp(160.0, 240.0),
                      child: _playing && !_disabled
                          ? _TurnPreviewRun(
                              key: ValueKey(_run),
                              style: widget.effectiveStyle,
                              backgroundColor: paperColor,
                              outgoing: sample(false),
                              incoming: sample(true),
                              onFinished: _finish,
                            )
                          : sample(_secondPage),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '仅为两页样例，不影响书籍和阅读进度',
              style: TextStyle(fontSize: 11, color: foreground),
            ),
          ],
        ],
      ),
    );
  }
}

/// Exists only during one playback, so completion also disposes its ticker,
/// shader and captured page images instead of retaining an idle renderer.
class _TurnPreviewRun extends StatefulWidget {
  const _TurnPreviewRun({
    super.key,
    required this.style,
    required this.backgroundColor,
    required this.outgoing,
    required this.incoming,
    required this.onFinished,
  });

  final ReaderPageTurnStyle style;
  final Color backgroundColor;
  final Widget outgoing;
  final Widget incoming;
  final VoidCallback onFinished;

  @override
  State<_TurnPreviewRun> createState() => _TurnPreviewRunState();
}

class _TurnPreviewRunState extends State<_TurnPreviewRun>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Timer _deadline;
  bool _started = false;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: readerTurnDuration,
      // The preview mirrors an explicit page turn; the system "remove
      // animations" flag must not turn it into a 5%-duration flick.
      animationBehavior: AnimationBehavior.preserve,
    );
    // Bound a slow/abandoned shader load too; a late capture disposes itself.
    _deadline = Timer(const Duration(seconds: 5), _finish);
  }

  void _ready() {
    if (!mounted || _started || _finished) return;
    _started = true;
    _controller.animateTo(1, curve: Curves.linear).then((_) => _finish());
  }

  void _finish() {
    if (!mounted || _finished) return;
    _finished = true;
    widget.onFinished();
  }

  @override
  void dispose() {
    _deadline.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ReaderPageRipple(
    style: widget.style,
    backgroundColor: widget.backgroundColor,
    outgoing: widget.outgoing,
    incoming: widget.incoming,
    progress: _controller,
    forward: true,
    onReady: _ready,
  );
}

class _TurnSamplePage extends StatelessWidget {
  const _TurnSamplePage({
    required this.value,
    required this.second,
    required this.backgroundColor,
    required this.textColor,
    required this.showImage,
    required this.fontFamily,
  });

  final ReaderPreferences value;
  final bool second;
  final Color backgroundColor;
  final Color textColor;
  final bool showImage;
  final String? fontFamily;

  @override
  Widget build(BuildContext context) {
    final isTexture = value.activeBackgroundType == 1;
    final rawPath = value.activeBackgroundPath;
    final imagePath = isTexture
        ? (ReaderBackgroundTextures.resolveAssetPath(rawPath) ?? '')
        : rawPath;
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: backgroundColor),
        if (showImage && imagePath.isNotEmpty)
          Opacity(
            opacity: value.backgroundImageAlpha,
            child: ReaderCustomBackground(
              path: imagePath,
              isAsset: isTexture,
              fallbackColor: backgroundColor,
              overlayMode: value.customImageOverlayMode,
              overlayOpacity: value.useCustomImage
                  ? value.customImageOverlayOpacity
                  : 0,
              lightText: value.customImageLightText,
              onError: () {},
            ),
          ),
        Padding(
          padding: const EdgeInsets.all(18),
          child: SingleChildScrollView(
            physics: const NeverScrollableScrollPhysics(),
            child: DefaultTextStyle(
              style: TextStyle(
                color: textColor,
                fontFamily: value.builtinSerifFont ? 'Home Serif' : fontFamily,
                fontSize: 16,
                height: 1.6,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    second ? '第二页 · 风从纸页间来' : '第一页 · 风从纸页间来',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    second
                        ? '窗外的风轻轻吹过，下一页的故事已在眼前。沿着清晰的文字，继续走向远方。'
                        : '午后的光落在书页上，字里行间藏着山川与远方。轻轻翻过这一页，让故事继续。',
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
