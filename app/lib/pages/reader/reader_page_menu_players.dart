part of '../reader_page.dart';

extension _ReaderPageMenuPlayers on _ReaderPageState {
  bool get _supportsReaderListening =>
      !widget.localOnly ||
      supportsSystemTts ||
      AudioPreferences.instance.listenEngine.value == ListenEngine.http;

  Widget _buildReaderMenuPlayers(
    ReaderThemePreset preset, {
    bool classic = false,
    bool desktop = false,
  }) => ReaderAudioBridge.buildMenuForBook(
    context,
    bookId: widget.bookId,
    builder: (context, currentBook) {
      final match = _videoMatch;
      // iOS 首版没有原生播放器（见 platform_capabilities.dart），观影入口点了
      // 只会推出一个起不来的播放页，所以与短剧 tab 一致整体不展示。
      final video =
          DramaFeaturePreferences.visible &&
          supportsVideoPlayback &&
          _preferences.showVideoButton &&
          match != null &&
          match.available;
      final reducedMotion =
          preset.isEink ||
          MediaQuery.disableAnimationsOf(context) ||
          MediaQuery.accessibleNavigationOf(context);
      return Stack(
        alignment: Alignment.bottomLeft,
        children: [
          if (!classic)
            ReaderEngineSwitch(
              bookId: widget.bookId,
              // 换引擎接续走阅读页自己的起播逻辑：偏好已在面板里写好，这里
              // 只管按它起播。起点仍是当前页第一段，跟随与高亮留在书页上。
              onSwitch: () => _openListening(fromPage: true),
              child: ReaderListenCapsuleHost(
                key: _readerCapsuleKey,
                monochrome: preset.isEink,
                // 只在同一本书里收起菜单；借用别书胶囊时保留回到朗读书籍的跳转。
                onOpenBook: currentBook
                    ? () => _setControlsVisible(false)
                    : null,
              ),
            ),
          if (video)
            // 73 = 听书钮的下边距 20 + 直径 42 + 两颗钮之间 11 的间隙；外层扩到
            // 48×48 点击热区（各向扩 3dp），视觉位置与间距完全不变。
            Padding(
              padding: EdgeInsets.only(right: 13, bottom: desktop ? 8 : 70),
              child: Align(
                alignment: Alignment.centerRight,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _loading || _error != null || _openingVideo
                      ? null
                      : () => unawaited(_openReaderVideo()),
                  child: SizedBox.square(
                    dimension: 48,
                    child: Center(
                      child: ReaderVideoButton(
                        menuVisibility: _controlsVisibility,
                        preset: preset,
                        cover: match.covers[match.seriesId] ?? '',
                        loading: _openingVideo,
                        onTap: _loading || _error != null
                            ? null
                            : () => unawaited(_openReaderVideo()),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (!desktop)
            IgnorePointer(
              ignoring: currentBook,
              child: ExcludeSemantics(
                excluding: currentBook,
                child: AnimatedSwitcher(
                  duration: reducedMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 250),
                  child: currentBook || !_supportsReaderListening
                      ? const SizedBox.shrink()
                      : Padding(
                          key: const ValueKey('reader-listen-entry'),
                          padding: const EdgeInsets.only(right: 13, bottom: 17),
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap:
                                  _loading ||
                                      _error != null ||
                                      _openingListening
                                  ? null
                                  : () => unawaited(
                                      _openListening(fromPage: true),
                                    ),
                              child: SizedBox.square(
                                dimension: 48,
                                child: Center(
                                  child: ReaderListenButton(
                                    preset: preset,
                                    loading: _openingListening,
                                    unavailable: _readerAudioUnavailable,
                                    // 默认引擎直接起播：不再弹「听书方式」面板挡在
                                    // 起播前面。引擎由设置里存的偏好决定，想换引擎
                                    // 去听书胶囊上那个三点（未播放时它就是「选择
                                    // 播放引擎」）。起点仍是当前页第一段。
                                    onTap: _loading || _error != null
                                        ? null
                                        : () => unawaited(
                                            _openListening(fromPage: true),
                                          ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
              ),
            ),
        ],
      );
    },
  );

  Widget _buildClassicFloatingCapsule(
    ReaderThemePreset preset,
    double chromeValue,
  ) => ReaderAudioBridge.buildMenuForBook(
    context,
    bookId: widget.bookId,
    builder: (context, currentBook) {
      final controlsBox =
          _classicControlsKey.currentContext?.findRenderObject() as RenderBox?;
      final openBottom =
          (controlsBox != null && controlsBox.hasSize
              ? controlsBox.size.height
              : 180.0) +
          4.0;
      final closedBottom = MediaQuery.paddingOf(context).bottom + 36.0;
      return _ClassicDraggableCapsule(
        chromeValue: chromeValue,
        closedBottom: closedBottom,
        openBottom: openBottom,
        reducedMotion:
            preset.isEink ||
            MediaQuery.disableAnimationsOf(context) ||
            MediaQuery.accessibleNavigationOf(context),
        child: ReaderEngineSwitch(
          bookId: widget.bookId,
          onSwitch: () => _openListening(fromPage: true),
          child: ReaderListenCapsuleHost(
            key: _readerCapsuleKey,
            monochrome: preset.isEink,
            // 同一本书（系统朗读）收起菜单且绝不重复 push 第二个 ReaderPage；
            // 别书保持 null，点本体直接切回正在听的那本书。
            onOpenBook: currentBook ? () => _setControlsVisible(false) : null,
          ),
        ),
      );
    },
  );

  bool get _readerAudioUnavailable {
    final tones = _readerTones;
    return !widget.localOnly &&
        tones != null &&
        !tones.hasFixedTone &&
        tones.ttsTones.isEmpty &&
        tones.narratorTones.isEmpty;
  }

  void _loadReaderMenuData() {
    unawaited(_loadVideoMatch());
    unawaited(_loadReaderTones());
  }

  Future<void> _loadReaderTones() async {
    if (widget.localOnly ||
        _chapters.isEmpty ||
        _readerTones != null ||
        _readerTonesRequest != null) {
      return;
    }
    final now = DateTime.now();
    if (_readerTonesAttempt != null &&
        now.difference(_readerTonesAttempt!) < const Duration(seconds: 15)) {
      return;
    }
    _readerTonesAttempt = now;
    final request = _readerTonesRequest = BackendRequest();
    try {
      final tones = await ApiClient.instance.withCancellation(
        request,
        () => ApiClient.instance.bookTones(_shelfEntry.id),
      );
      if (mounted && !request.isCancelled) {
        _setState(() => _readerTones = tones);
      }
    } catch (_) {
      // Unknown availability is retryable, not a copyright denial.
    } finally {
      if (identical(_readerTonesRequest, request)) _readerTonesRequest = null;
    }
  }
}

/// 经典模式单一常驻听书胶囊容器：
/// - 菜单关闭时位于页脚安全区上方，支持自由拖动并在松手时吸附左/右边（仅在当前阅读会话内记忆位置）；
/// - 菜单打开时平滑移动到菜单面板左上方，与右下角「看」「听」互不遮挡，消除双实例闪断。
class _ClassicDraggableCapsule extends StatefulWidget {
  const _ClassicDraggableCapsule({
    required this.chromeValue,
    required this.closedBottom,
    required this.openBottom,
    required this.reducedMotion,
    required this.child,
  });

  final double chromeValue;
  final double closedBottom;
  final double openBottom;
  final bool reducedMotion;
  final Widget child;

  @override
  State<_ClassicDraggableCapsule> createState() =>
      _ClassicDraggableCapsuleState();
}

class _ClassicDraggableCapsuleState extends State<_ClassicDraggableCapsule> {
  static const double _capsuleWidth = 196.0;
  static const double _capsuleHeight = 62.0;

  bool _snapRight = false;
  double? _customBottom;
  Offset? _dragOffset;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final t = widget.chromeValue.clamp(0.0, 1.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        final maxH = constraints.maxHeight;
        final minBottom = widget.closedBottom;
        final maxBottom = math.max(
          minBottom,
          maxH - media.padding.top - 48.0 - _capsuleHeight,
        );
        final closedBottom = (_customBottom ?? minBottom).clamp(
          minBottom,
          maxBottom,
        );
        final closedLeft = _snapRight
            ? math.max(0.0, maxW - _capsuleWidth)
            : 0.0;
        final openLeft = 0.0;
        final openBottom = widget.openBottom.clamp(minBottom, maxBottom);

        final restLeft = closedLeft + (openLeft - closedLeft) * t;
        final restBottom = closedBottom + (openBottom - closedBottom) * t;

        final isDragging = _dragOffset != null && t == 0;
        final double left = isDragging
            ? _dragOffset!.dx
                  .clamp(0.0, math.max(0.0, maxW - _capsuleWidth))
                  .toDouble()
            : restLeft;
        final double bottom = isDragging
            ? _dragOffset!.dy.clamp(minBottom, maxBottom).toDouble()
            : restBottom;

        return Stack(
          clipBehavior: Clip.none,
          children: [
            AnimatedPositioned(
              duration: isDragging || widget.reducedMotion || t > 0
                  ? Duration.zero
                  : const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              left: left,
              bottom: bottom,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: t > 0
                    ? null
                    : (_) => setState(() {
                        _dragOffset = Offset(restLeft, restBottom);
                      }),
                onPanUpdate: t > 0
                    ? null
                    : (details) => setState(() {
                        final cur = _dragOffset ?? Offset(restLeft, restBottom);
                        _dragOffset = Offset(
                          (cur.dx + details.delta.dx).clamp(
                            0.0,
                            math.max(0.0, maxW - _capsuleWidth),
                          ),
                          (cur.dy - details.delta.dy).clamp(
                            minBottom,
                            maxBottom,
                          ),
                        );
                      }),
                onPanEnd: t > 0
                    ? null
                    : (_) => setState(() {
                        final cur = _dragOffset ?? Offset(restLeft, restBottom);
                        _snapRight = cur.dx + _capsuleWidth / 2 >= maxW / 2;
                        _customBottom = cur.dy.clamp(minBottom, maxBottom);
                        _dragOffset = null;
                      }),
                onPanCancel: () {
                  if (_dragOffset != null) {
                    setState(() => _dragOffset = null);
                  }
                },
                child: widget.child,
              ),
            ),
          ],
        );
      },
    );
  }
}
