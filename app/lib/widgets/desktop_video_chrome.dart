import 'desktop_volume_control.dart';
import '../services/player_panel_preferences.dart';
import '../services/player_preferences.dart';
import '../models/media_item.dart';

import 'dart:async';
import 'dart:math' as math;

import '../pages/plugin_source_pages.dart';
import '../pages/search_page.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/desktop_platform.dart';
import 'desktop_shell_scope.dart';
import 'video_player_chrome.dart';
import 'windows_hongguo_player_drawer.dart';
import 'player/playlet_clear_screen_button.dart';
import 'player/playlet_danmaku_layer.dart';
import 'player/playlet_danmaku_settings.dart';
import 'player/player_statistics_overlay.dart';

class DesktopVideoChrome extends StatefulWidget {
  const DesktopVideoChrome({
    super.key,
    required this.configuration,
    required this.onRateSelected,
    this.onVolumeSelected,
    this.routeVisible = true,
  });
  final VideoPlayerChrome configuration;
  final Future<void> Function(double) onRateSelected;
  final Future<void> Function(double)? onVolumeSelected;
  final bool routeVisible;
  @override
  State<DesktopVideoChrome> createState() => _DesktopVideoChromeState();
}

class _DesktopVideoChromeState extends State<DesktopVideoChrome> {
  VideoPlayerChrome get c => widget.configuration;
  bool get _windowsHongguo => isWindowsDesktop && c.shortSeries;
  bool _visible = true;
  final _playerFocus = FocusNode();
  final _transportFocus = FocusNode();
  bool _keyboardNavigation = false;
  bool _dockCollapsed = false;
  bool _clearScreen = false;
  bool _miniHovered = false;
  int _drawerTab = 0;
  bool _statisticsVisible = false;
  final Object _cleanScreenOwner = Object();
  final _volume = ValueNotifier<double>(1);
  bool _volumeOpen = false;
  double _rate = 1;
  double? _scrub;
  Timer? _hide;
  final _position = ValueNotifier<Duration>(Duration.zero);
  StreamSubscription<Duration>? _positionSub;
  final _catalogController = ScrollController();

  // 选集网格几何：面板宽固定 304，桌面鼠标操作按 6 列小按钮排（旧版
  // 4 列大按钮一屏约 24 集，这个密度一屏两倍以上，长剧翻集不再逐屏
  // 滚）。行距由这些常量反推，区间跳集与「回到当前集」靠它算滚动
  // 偏移，改几何必须同步这里。
  static const _catalogWidth = 304.0;
  static const _catalogColumns = 6;
  static const _catalogSpacing = 6.0;
  static const _catalogGridPadding = 12.0;
  static const _catalogAspectRatio = 1.45;
  static const _catalogSegmentSize = 50;

  double get _catalogRowPitch {
    final cellWidth =
        (_catalogWidth -
            _catalogGridPadding * 2 -
            _catalogSpacing * (_catalogColumns - 1)) /
        _catalogColumns;
    return cellWidth / _catalogAspectRatio + _catalogSpacing;
  }

  @override
  void initState() {
    super.initState();
    _bindPosition();
    _scrollCatalogTo(c.currentIndex, animate: false);
    unawaited(
      PlayerPreferences.loadPlaybackRate().then((value) {
        if (mounted) setState(() => _rate = value);
      }),
    );
    _volume.value = c.defaultMute
        ? 0
        : PlayerPanelPreferences.sessionVolumeLevel;
    DesktopPlatform.fullscreen.addListener(_fullscreenChanged);
    if (_windowsHongguo && DesktopPlatform.fullscreen.value) _scheduleHide();
    DesktopPlatform.miniWindowMode.addListener(_syncCleanScreenShell);
  }

  void _bindPosition() {
    _positionSub?.cancel();
    _position.value = c.player?.position ?? Duration.zero;
    _positionSub = c.player?.positionStream.listen(
      (value) => _position.value = value,
    );
  }

  @override
  void didUpdateWidget(covariant DesktopVideoChrome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.configuration.player != c.player) _bindPosition();
    if ((oldWidget.configuration.defaultMute != c.defaultMute &&
            c.defaultMute != (_volume.value == 0)) ||
        oldWidget.configuration.player != c.player) {
      _volume.value = c.defaultMute
          ? 0
          : PlayerPanelPreferences.sessionVolumeLevel;
    }
    if (oldWidget.configuration.seriesId != c.seriesId) {
      _drawerTab = 0;
      _dockCollapsed = false;
    }
    if (oldWidget.configuration.currentIndex != c.currentIndex) {
      _ensureCatalogCurrentVisible();
    }
    final previous = oldWidget.configuration;
    if (_windowsHongguo &&
        DesktopPlatform.fullscreen.value &&
        (previous.playing != c.playing ||
            previous.enabled != c.enabled ||
            previous.transientPlaybackGap != c.transientPlaybackGap ||
            previous.player != c.player)) {
      if (!c.playing && !c.transientPlaybackGap) _visible = true;
      if (_visible && c.playing) _scheduleHide();
    }
    if (oldWidget.routeVisible != widget.routeVisible ||
        oldWidget.configuration.seriesTitle != c.seriesTitle ||
        oldWidget.configuration.title != c.title) {
      _syncCleanScreenShell();
    }
  }

  bool get _ready => c.enabled && c.player?.isCreated == true;
  bool get _inMiniWindow =>
      DesktopPlatform.miniWindowMode.value == DesktopMiniWindowMode.player;

  double get _currentVideoAspect {
    final videoWidth = c.player?.videoWidth ?? 0;
    final videoHeight = c.player?.videoHeight ?? 0;
    if (videoWidth > 0 && videoHeight > 0) return videoWidth / videoHeight;
    return _windowsHongguo
        ? (c.currentEpisodeVertical == false ? 16 / 9 : 9 / 16)
        : 16 / 9;
  }

  void _fullscreenChanged() {
    _syncCleanScreenShell();
    if (_windowsHongguo && DesktopPlatform.fullscreen.value) _show();
  }

  void _syncCleanScreenShell() {
    if (!isWindowsDesktop) return;
    if (_clearScreen &&
        widget.routeVisible &&
        !DesktopPlatform.fullscreen.value &&
        !DesktopPlatform.isMiniWindow) {
      DesktopShellState.setPlayerCleanScreen(
        DesktopPlayerCleanScreen(
          owner: _cleanScreenOwner,
          title: c.seriesTitle.isNotEmpty ? c.seriesTitle : c.title,
        ),
      );
    } else {
      DesktopShellState.clearPlayerCleanScreen(_cleanScreenOwner);
    }
  }

  void _toggleClearScreen([bool? next]) {
    final target = next ?? !_clearScreen;
    if (_clearScreen == target) return;
    setState(() {
      _clearScreen = target;
      if (target) {
        _statisticsVisible = false;
      } else {
        _visible = true;
      }
    });
    _syncCleanScreenShell();
    if (!target) _show();
  }

  Future<void> _toggleMiniWindow() async {
    if (_inMiniWindow) {
      await DesktopPlatform.instance.exitMiniWindow();
    } else {
      await DesktopPlatform.instance.enterMiniWindow(
        DesktopMiniWindowMode.player,
        aspectRatio: _currentVideoAspect,
      );
    }
    if (mounted) {
      _syncCleanScreenShell();
      _show();
    }
  }

  @override
  void dispose() {
    DesktopPlatform.fullscreen.removeListener(_fullscreenChanged);
    DesktopPlatform.miniWindowMode.removeListener(_syncCleanScreenShell);
    DesktopShellState.clearPlayerCleanScreen(_cleanScreenOwner);
    _hide?.cancel();
    _playerFocus.dispose();
    _transportFocus.dispose();
    _positionSub?.cancel();
    _catalogController.dispose();
    _position.dispose();
    _volume.dispose();
    if (DesktopPlatform.miniWindowMode.value == DesktopMiniWindowMode.player) {
      unawaited(DesktopPlatform.instance.exitMiniWindow());
    }
    if (DesktopPlatform.fullscreen.value) {
      unawaited(DesktopPlatform.instance.setFullscreen(false));
    }
    super.dispose();
  }

  void _show() {
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  void _showFromPointer(PointerEvent _) {
    _keyboardNavigation = false;
    _show();
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (_volumeOpen) return;
    _hide = Timer(const Duration(seconds: 3), () {
      if (mounted && c.playing && _scrub == null) {
        if (_transportFocus.hasFocus) {
          if (_keyboardNavigation) return;
          _playerFocus.requestFocus();
        }
        setState(() => _visible = false);
      }
    });
  }

  Future<void> _toggle() async {
    if (!_ready || c.interactionBlocked) return;
    try {
      c.player!.playWhenReady
          ? await c.player!.pause()
          : await c.player!.play();
    } catch (e) {
      c.onError(e);
    }
    _show();
  }

  Future<void> _seek(Duration target) async {
    if (!_ready) return;
    final end = c.duration.inMilliseconds;
    target = Duration(
      milliseconds: target.inMilliseconds.clamp(0, math.max(0, end)),
    );
    try {
      await c.player!.seek(target);
      c.onSeeked?.call(target);
    } catch (e) {
      c.onError(e);
    }
  }

  Future<void> _changeVolume(double value) async {
    _volume.value = value;
    try {
      await (widget.onVolumeSelected?.call(value) ??
          c.player?.setVolume(value));
    } catch (_) {
      // The current player may already be retiring during an episode switch.
    }
  }

  Widget _volumeButton(double size) => ValueListenableBuilder<double>(
    valueListenable: _volume,
    builder: (_, value, _) {
      final control = DesktopVolumeControl(
        size: size,
        value: value,
        unmute: PlayerPanelPreferences.takeUnmuteLevel,
        onChanged: _changeVolume,
        onOpenChanged: (open) {
          if (!mounted) return;
          _volumeOpen = open;
          _show();
        },
      );
      if (!isWindowsDesktop) return control;
      return Tooltip(
        message: 'Ctrl+Shift+D 采集音频诊断',
        // Leave touch long-press to the volume popup. Hover still shows the hint.
        triggerMode: TooltipTriggerMode.manual,
        preferBelow: true,
        child: control,
      );
    },
  );

  Future<void> _full() =>
      DesktopPlatform.instance.setFullscreen(!DesktopPlatform.fullscreen.value);

  /// 画面区滚轮：宿主接了切剧回调才响应，纵向滚动转 ±1（下滚下一条）。
  /// 监听层只盖画面区，停靠面板的选集网格不在其命中路径内，照常自滚。
  void _onPointerSignal(PointerEvent event) {
    final navigate = c.onWheelNavigate;
    if (navigate == null || event is! PointerScrollEvent) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    navigate(dy > 0 ? 1 : -1);
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent || c.interactionBlocked) {
      return KeyEventResult.ignored;
    }
    if (FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<EditableText>() !=
        null) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    final noModifiers =
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed;
    if (key == LogicalKeyboardKey.tab &&
        _windowsHongguo &&
        DesktopPlatform.fullscreen.value &&
        !_clearScreen &&
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed) {
      _keyboardNavigation = true;
      final hidden = !_visible;
      _show();
      if (!hidden) return KeyEventResult.ignored;
      // Re-enable the transport before traversing it on the first Tab.
      final backwards = keyboard.isShiftPressed;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_playerFocus.hasPrimaryFocus) return;
        backwards ? _playerFocus.previousFocus() : _playerFocus.nextFocus();
      });
      return KeyEventResult.handled;
    }
    if (isWindowsDesktop &&
        key == LogicalKeyboardKey.keyD &&
        keyboard.isControlPressed &&
        keyboard.isShiftPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed &&
        _ready) {
      DesktopPlatform.instance.diagnoseWindowsAudio(
        c.player?.playerId,
        _volume.value,
      );
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('正在采集音频诊断，可在运行日志中搜索 windows-audio'),
          duration: Duration(seconds: 2),
        ),
      );
    } else if (key == LogicalKeyboardKey.space && noModifiers) {
      unawaited(_toggle());
    } else if (key == LogicalKeyboardKey.arrowLeft && noModifiers) {
      unawaited(
        _seek(
          (c.player?.position ?? Duration.zero) - const Duration(seconds: 10),
        ),
      );
    } else if (key == LogicalKeyboardKey.arrowRight && noModifiers) {
      unawaited(
        _seek(
          (c.player?.position ?? Duration.zero) + const Duration(seconds: 10),
        ),
      );
    } else if ((key == LogicalKeyboardKey.arrowUp ||
            key == LogicalKeyboardKey.arrowDown) &&
        noModifiers) {
      unawaited(
        _changeVolume(
          DesktopVolumeControl.step(
            _volume.value,
            key == LogicalKeyboardKey.arrowUp,
          ),
        ),
      );
    } else if (key == LogicalKeyboardKey.keyF && noModifiers) {
      unawaited(_full());
    } else if (key == LogicalKeyboardKey.keyC && noModifiers) {
      _toggleClearScreen();
    } else if (key == LogicalKeyboardKey.keyM && noModifiers) {
      unawaited(_toggleMiniWindow());
    } else if (key == LogicalKeyboardKey.escape) {
      if (DesktopPlatform.fullscreen.value) {
        unawaited(_full());
      } else if (_clearScreen) {
        _toggleClearScreen(false);
      } else if (_inMiniWindow) {
        unawaited(DesktopPlatform.instance.exitMiniWindow());
      } else {
        return KeyEventResult.ignored;
      }
    } else {
      return KeyEventResult.ignored;
    }
    _show();
    return KeyEventResult.handled;
  }

  String _time(Duration value) {
    final seconds = math.max(0, value.inSeconds);
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  /// 把选集网格滚到 [index] 所在行（行顶对齐，钳制在可滚范围内）。
  /// 网格可能还没挂载（弹窗刚打开、面板刚展开），统一推到帧后执行，
  /// 没挂上时再等一帧。
  void _scrollCatalogTo(int index, {required bool animate, int retries = 1}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_catalogController.hasClients) {
        if (retries > 0) {
          _scrollCatalogTo(index, animate: animate, retries: retries - 1);
        }
        return;
      }
      final position = _catalogController.position;
      final target = ((index ~/ _catalogColumns) * _catalogRowPitch).clamp(
        0.0,
        position.maxScrollExtent,
      );
      if (animate) {
        unawaited(
          _catalogController.animateTo(
            target,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          ),
        );
      } else {
        _catalogController.jumpTo(target);
      }
    });
  }

  /// 切集后把当前集滚进视野；在视野内就不动，免得用户正翻网格时被拽走。
  void _ensureCatalogCurrentVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_catalogController.hasClients) return;
      final position = _catalogController.position;
      final rowTop = (c.currentIndex ~/ _catalogColumns) * _catalogRowPitch;
      final rowBottom = rowTop + _catalogRowPitch - _catalogSpacing;
      if (rowTop < position.pixels ||
          rowBottom > position.pixels + position.viewportDimension) {
        _scrollCatalogTo(c.currentIndex, animate: true);
      }
    });
  }

  /// 选集目录：停靠面板与弹窗共用。[docked] 为真时是停靠态——头部更
  /// 紧凑（剧名 2 行、简介 3 行），且剧名行右端带收起按钮；弹窗没有收起
  /// 概念（按钮不在这里出现），保持剧名 3 行、简介 5 行。
  Widget _catalog({bool docked = false}) {
    if (!_windowsHongguo) return _legacyCatalog(docked: docked);
    return WindowsHongguoPlayerDrawer(
      configuration: c,
      selectedTab: _drawerTab,
      onTabSelected: (tab) => setState(() => _drawerTab = tab),
      onClose: () {
        if (docked) {
          setState(() => _dockCollapsed = true);
        } else {
          Navigator.of(context).pop();
        }
      },
    );
  }

  Widget _legacyCatalog({bool docked = false}) => SizedBox(
    width: _catalogWidth,
    child: ColoredBox(
      color: const Color(0xff1c1c1f),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: docked
              ? Border(
                  left: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
                )
              : null,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight / 2,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Text(
                                    c.seriesTitle.isEmpty
                                        ? c.title
                                        : c.seriesTitle,
                                    maxLines: docked ? 2 : 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 19,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                if (docked)
                                  IconButton(
                                    tooltip: '收起面板',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () =>
                                        setState(() => _dockCollapsed = true),
                                    icon: const Icon(Icons.view_sidebar),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              hasCompleteEpisodeCatalogue(c.episodes)
                                  ? '共 ${c.episodes.length} 集 · ${c.episodeLabel}'
                                  : '完整目录暂不可用',
                              style: const TextStyle(color: Colors.white60),
                            ),
                            if (c.synopsis.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Text(
                                c.synopsis,
                                maxLines: docked ? 3 : 5,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                  height: 1.45,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          if (c.onOpenSeriesDetail != null)
                            TextButton(
                              onPressed: c.onOpenSeriesDetail,
                              child: const Text('作品详情'),
                            ),
                          if (c.onComments != null)
                            TextButton(
                              onPressed: c.onComments,
                              child: Text('评论 ${c.commentCount}'),
                            ),
                          if (c.onOpenOfflineCache != null)
                            TextButton(
                              onPressed: c.onOpenOfflineCache,
                              child: const Text('下载'),
                            ),
                          if (c.onOpenListenMode != null)
                            TextButton(
                              onPressed: c.onOpenListenMode,
                              child: const Text('听剧'),
                            ),
                          if (c.onOpenRelatedSeries != null)
                            TextButton(
                              onPressed: c.onOpenRelatedSeries,
                              child: const Text('同系列'),
                            ),
                        ],
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        child: Text(
                          '选集',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      // 长剧（如 600+ 集）逐行翻太慢：给一段 50 集的区间跳集，
                      // 外加一枚随时回到当前集的定位 chip。排布用流式换行：旧版横向
                      // 滚动列表在 304 宽面板里只露得出前两三枚，第 4 段起被切且没有
                      // 任何可横滑的提示（滚轮在这一行还是竖向、滑不动），等于不存
                      // 在；换行后全部段一目了然，长剧多占几行是已知取舍。
                      if (c.episodes.length > _catalogSegmentSize)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              ActionChip(
                                avatar: const Icon(Icons.my_location, size: 14),
                                label: const Text('当前集'),
                                labelStyle: const TextStyle(fontSize: 12),
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                onPressed: () => _scrollCatalogTo(
                                  c.currentIndex,
                                  animate: true,
                                ),
                              ),
                              for (
                                var start = 0;
                                start < c.episodes.length;
                                start += _catalogSegmentSize
                              )
                                ChoiceChip(
                                  label: Text(
                                    '${start + 1}-${math.min(start + _catalogSegmentSize, c.episodes.length)}',
                                  ),
                                  labelStyle: const TextStyle(fontSize: 12),
                                  selected:
                                      c.currentIndex >= start &&
                                      c.currentIndex <
                                          start + _catalogSegmentSize,
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  onSelected: (_) =>
                                      _scrollCatalogTo(start, animate: true),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: GridView.builder(
                  controller: _catalogController,
                  padding: const EdgeInsets.fromLTRB(
                    _catalogGridPadding,
                    0,
                    _catalogGridPadding,
                    16,
                  ),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: _catalogColumns,
                    mainAxisSpacing: _catalogSpacing,
                    crossAxisSpacing: _catalogSpacing,
                    childAspectRatio: _catalogAspectRatio,
                  ),
                  itemCount: c.episodes.length,
                  itemBuilder: (context, index) => FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      padding: EdgeInsets.zero,
                      backgroundColor: index == c.currentIndex
                          ? const Color(0xffef5038)
                          : const Color(0xff2c2c30),
                      foregroundColor:
                          c.watchedEpisodes.contains(index) &&
                              index != c.currentIndex
                          ? Colors.white54
                          : Colors.white,
                    ),
                    onPressed: () => c.onSelectEpisode(index),
                    child: Text(
                      c.episodes[index].hasKnownIndex ? '${index + 1}' : '当前',
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  Future<void> _showCatalog() {
    // 弹窗打开后把网格定位到当前集（帧后执行，等网格挂载）。
    _scrollCatalogTo(c.currentIndex, animate: false);
    return showDialog<void>(
      context: context,
      builder: (context) => Theme(
        data: ThemeData.dark(useMaterial3: true),
        child: Dialog(
          alignment: Alignment.centerRight,
          insetPadding: const EdgeInsets.all(12),
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height - 24,
            child: _catalog(),
          ),
        ),
      ),
    );
  }

  void _openDrawer(int tab, bool canDock) {
    setState(() {
      _drawerTab = tab;
      if (canDock) _dockCollapsed = false;
    });
    if (!canDock) unawaited(_showCatalog());
  }

  Widget _fullscreenTransport(Widget transport) => Focus(
    focusNode: _transportFocus,
    canRequestFocus: false,
    descendantsAreFocusable: _visible,
    child: IgnorePointer(
      ignoring: !_visible,
      child: AnimatedOpacity(
        opacity: _visible ? 1 : 0,
        duration: const Duration(milliseconds: 150),
        child: transport,
      ),
    ),
  );

  Widget _hongguoTransport(bool full, bool canDock) => SizedBox(
    height: 88,
    child: StreamBuilder<Duration>(
      stream: c.player?.positionStream,
      initialData: c.player?.position ?? Duration.zero,
      builder: (context, snapshot) {
        final position = snapshot.data ?? Duration.zero;
        final max = math.max(1, c.duration.inMilliseconds).toDouble();
        return DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x22000000), Color(0xdd000000)],
            ),
          ),
          child: Column(
            children: [
              SizedBox(
                height: 28,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 4,
                    ),
                  ),
                  child: Slider(
                    value: (_scrub ?? position.inMilliseconds.toDouble()).clamp(
                      0,
                      max,
                    ),
                    max: max,
                    activeColor: const Color(0xffff4b3e),
                    onChanged: _ready
                        ? (value) => setState(() => _scrub = value)
                        : null,
                    onChangeEnd: (value) {
                      unawaited(_seek(Duration(milliseconds: value.round())));
                      setState(() => _scrub = null);
                      _show();
                    },
                  ),
                ),
              ),
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            IconButton(
                              tooltip: '播放 / 暂停（空格）',
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints.tightFor(
                                width: 36,
                                height: 36,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: _ready ? _toggle : null,
                              icon: Icon(
                                c.playing ? Icons.pause : Icons.play_arrow,
                              ),
                            ),
                            IconButton(
                              tooltip: '上一集',
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints.tightFor(
                                width: 34,
                                height: 36,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: c.currentIndex > 0
                                  ? () => c.onSelectEpisode(c.currentIndex - 1)
                                  : null,
                              icon: const Icon(Icons.chevron_left),
                            ),
                            IconButton(
                              tooltip: '下一集',
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints.tightFor(
                                width: 34,
                                height: 36,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: c.currentIndex + 1 < c.episodes.length
                                  ? () => c.onSelectEpisode(c.currentIndex + 1)
                                  : null,
                              icon: const Icon(Icons.chevron_right),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              child: Text(
                                '${_time(position)} / ${_time(c.duration)}',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            if (c.onToggleDanmaku != null)
                              IconButton(
                                tooltip: '弹幕开关',
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints.tightFor(
                                  width: 34,
                                  height: 36,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: c.onToggleDanmaku,
                                icon: Icon(
                                  c.danmakuEnabled
                                      ? Icons.subtitles
                                      : Icons.subtitles_off,
                                  size: 18,
                                ),
                              ),
                            _DesktopPlayerMenu(
                              label: '倍速',
                              items: [
                                for (final rate
                                    in PlayerPreferences.playbackRates)
                                  MenuItemButton(
                                    onPressed: () {
                                      setState(() => _rate = rate);
                                      unawaited(widget.onRateSelected(rate));
                                    },
                                    child: Text('${rate}x'),
                                  ),
                              ],
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 8,
                                ),
                                child: Text(
                                  '${_rate}x',
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                              ),
                            ),
                            if (c.qualityVariants.isNotEmpty &&
                                c.onQualitySelected != null)
                              _DesktopPlayerMenu(
                                label: '清晰度',
                                items: [
                                  for (final variant in c.qualityVariants)
                                    MenuItemButton(
                                      onPressed: () =>
                                          c.onQualitySelected!(variant),
                                      child: Text(variant.name),
                                    ),
                                ],
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 8,
                                  ),
                                  child: Text(
                                    '清晰度',
                                    style: TextStyle(fontSize: 12.5),
                                  ),
                                ),
                              ),
                            _DesktopPlayerMenu(
                              label: '更多播放控制',
                              items: [
                                MenuItemButton(
                                  onPressed: _ready
                                      ? () => _seek(
                                          position -
                                              const Duration(seconds: 10),
                                        )
                                      : null,
                                  child: const Text('快退 10 秒'),
                                ),
                                MenuItemButton(
                                  onPressed: _ready
                                      ? () => _seek(
                                          position +
                                              const Duration(seconds: 10),
                                        )
                                      : null,
                                  child: const Text('快进 10 秒'),
                                ),
                              ],
                              child: const Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 8,
                                ),
                                child: Icon(Icons.more_horiz, size: 18),
                              ),
                            ),
                            IconButton(
                              key: const ValueKey('desktop-player-statistics'),
                              tooltip: '详细统计信息',
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints.tightFor(
                                width: 34,
                                height: 36,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: () => setState(
                                () => _statisticsVisible = !_statisticsVisible,
                              ),
                              icon: const Icon(Icons.query_stats, size: 18),
                            ),
                          ],
                        ),
                      ),
                    ),
                    _volumeButton(34),
                    IconButton(
                      key: const ValueKey('desktop-player-clear-screen'),
                      tooltip: _clearScreen ? '退出清屏 (C / Esc)' : '清屏观看 (C)',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(
                        width: 34,
                        height: 36,
                      ),
                      padding: EdgeInsets.zero,
                      onPressed: _toggleClearScreen,
                      icon: PlayletClearScreenIcon(
                        color: _clearScreen
                            ? const Color(0xffff4b3e)
                            : Colors.white,
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('desktop-player-mini-window'),
                      tooltip: '迷你窗 (M)',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(
                        width: 34,
                        height: 36,
                      ),
                      padding: EdgeInsets.zero,
                      onPressed: _toggleMiniWindow,
                      icon: const Icon(
                        LucideIcons.picture_in_picture_2,
                        size: 18,
                      ),
                    ),
                    IconButton(
                      tooltip: '全屏（F / Esc）',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(
                        width: 34,
                        height: 36,
                      ),
                      padding: EdgeInsets.zero,
                      onPressed: _full,
                      icon: Icon(
                        full ? Icons.fullscreen_exit : Icons.fullscreen,
                        size: 20,
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => _openDrawer(1, canDock),
                      child: const Text('评论'),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => _openDrawer(0, canDock),
                      child: const Text('选集'),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => _openDrawer(2, canDock),
                      child: const Text('弹幕'),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    ),
  );

  void _openHongguoSearch() {
    if (!usingDefaultBookSource) {
      unawaited(openBookSourceSearch(context));
      return;
    }
    Navigator.of(context).push(
      SearchRoute.open<void>(
        context,
        builder: (_) =>
            const SearchPage(initialCategory: SearchCategory.general),
      ),
    );
  }

  Widget _titleBar({required bool docked, required bool canDock}) => SizedBox(
    height: 48,
    child: Row(
      children: [
        const SizedBox(width: 16),
        if (_windowsHongguo) ...[
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Text(
              c.seriesTitle.isNotEmpty ? c.seriesTitle : c.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Material(
              color: const Color(0xff15161b),
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                key: const ValueKey('windows-player-search'),
                borderRadius: BorderRadius.circular(8),
                onTap: _openHongguoSearch,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  child: Row(
                    children: [
                      Icon(Icons.search, size: 16, color: Colors.white54),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '搜索短剧、漫剧、演员…',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white54, fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xff24252b),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Text(
              '第${c.currentIndex + 1}集',
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ] else
          Expanded(
            child: docked
                ? const SizedBox.shrink()
                : Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        if (canDock && !docked)
          IconButton(
            tooltip: '展开面板',
            onPressed: () {
              setState(() => _dockCollapsed = false);
              _scrollCatalogTo(c.currentIndex, animate: false);
            },
            icon: const Icon(Icons.view_sidebar_outlined),
          ),
        if (!canDock)
          IconButton(
            tooltip: '选集与作品信息',
            onPressed: _showCatalog,
            icon: const Icon(Icons.view_list),
          ),
      ],
    ),
  );

  Widget _clearScreenExitPill() => Positioned(
    right: 20,
    bottom: 20,
    child: AnimatedOpacity(
      opacity: _visible || !c.playing ? 0.96 : 0.45,
      duration: const Duration(milliseconds: 160),
      child: Material(
        color: const Color(0xB3121318),
        shape: StadiumBorder(
          side: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('desktop-player-clear-screen-exit'),
          onTap: () => _toggleClearScreen(false),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(LucideIcons.eye, size: 15, color: Colors.white),
                SizedBox(width: 6),
                Text(
                  '退出清屏',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _buildMiniPlayer(BuildContext context, Widget pictureContent) {
    final seriesName = c.seriesTitle.isNotEmpty ? c.seriesTitle : c.title;
    final episodeTag = c.episodes.isNotEmpty ? '第${c.currentIndex + 1}集' : '';
    final headerTitle = episodeTag.isEmpty
        ? seriesName
        : seriesName.contains(episodeTag)
        ? seriesName
        : '$seriesName · $episodeTag';
    final showHud = _miniHovered || _visible || !c.playing || _scrub != null;
    return DecoratedBox(
      key: const ValueKey('desktop-player-mini-stage'),
      decoration: BoxDecoration(
        color: Colors.black,
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: MouseRegion(
        onEnter: (_) {
          setState(() => _miniHovered = true);
          _show();
        },
        onHover: (_) => _show(),
        onExit: (_) => setState(() => _miniHovered = false),
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            fit: StackFit.expand,
            children: [
              Center(child: pictureContent),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: AnimatedOpacity(
                  opacity: showHud ? 1 : 0,
                  duration: const Duration(milliseconds: 140),
                  child: IgnorePointer(
                    ignoring: !showHud,
                    child: Container(
                      key: const ValueKey('desktop-player-mini-header'),
                      height: 36,
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0xD8000000), Colors.transparent],
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              onPanStart: (_) => unawaited(
                                DesktopPlatform.instance.startWindowDragging(),
                              ),
                              onDoubleTap: _toggleMiniWindow,
                              child: SizedBox(
                                height: 36,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Padding(
                                    padding: const EdgeInsets.only(
                                      left: 10,
                                      right: 4,
                                    ),
                                    child: Text(
                                      headerTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          ValueListenableBuilder<bool>(
                            valueListenable: DesktopPlatform.alwaysOnTop,
                            builder: (context, pinned, _) => _MiniIconButton(
                              key: const ValueKey('desktop-player-mini-pin'),
                              tooltip: pinned ? '取消置顶' : '窗口置顶',
                              icon: pinned
                                  ? LucideIcons.pin
                                  : LucideIcons.pin_off,
                              color: pinned
                                  ? const Color(0xffff4b3e)
                                  : Colors.white,
                              onTap: () => unawaited(
                                DesktopPlatform.instance.toggleAlwaysOnTop(),
                              ),
                            ),
                          ),
                          _MiniIconButton(
                            key: const ValueKey('desktop-player-mini-restore'),
                            tooltip: '还原窗口 (M / Esc)',
                            icon: LucideIcons.maximize_2,
                            color: Colors.white,
                            onTap: _toggleMiniWindow,
                          ),
                          _MiniIconButton(
                            key: const ValueKey('desktop-player-mini-close'),
                            tooltip: '关闭',
                            icon: LucideIcons.x,
                            color: Colors.white,
                            hoverBackground: const Color(0xFFC42B1C),
                            onTap: () => unawaited(
                              DesktopPlatform.instance.closeWindow(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (!_clearScreen)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: AnimatedOpacity(
                    opacity: showHud ? 1 : 0,
                    duration: const Duration(milliseconds: 140),
                    child: IgnorePointer(
                      ignoring: !showHud,
                      child: Container(
                        key: const ValueKey('desktop-player-mini-controls'),
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Color(0xDD000000)],
                          ),
                        ),
                        padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
                        child: StreamBuilder<Duration>(
                          stream: c.player?.positionStream,
                          initialData: c.player?.position ?? Duration.zero,
                          builder: (context, snapshot) {
                            final position = snapshot.data ?? Duration.zero;
                            final max = math
                                .max(1, c.duration.inMilliseconds)
                                .toDouble();
                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  height: 18,
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: 2.5,
                                      overlayShape:
                                          const RoundSliderOverlayShape(
                                            overlayRadius: 9,
                                          ),
                                      thumbShape: const RoundSliderThumbShape(
                                        enabledThumbRadius: 4,
                                      ),
                                    ),
                                    child: Slider(
                                      value:
                                          (_scrub ??
                                                  position.inMilliseconds
                                                      .toDouble())
                                              .clamp(0, max),
                                      max: max,
                                      activeColor: const Color(0xffff4b3e),
                                      onChanged: _ready
                                          ? (value) =>
                                                setState(() => _scrub = value)
                                          : null,
                                      onChangeEnd: (value) {
                                        unawaited(
                                          _seek(
                                            Duration(
                                              milliseconds: value.round(),
                                            ),
                                          ),
                                        );
                                        setState(() => _scrub = null);
                                        _show();
                                      },
                                    ),
                                  ),
                                ),
                                Row(
                                  children: [
                                    _MiniIconButton(
                                      key: const ValueKey(
                                        'desktop-player-mini-play-pause',
                                      ),
                                      tooltip: '播放 / 暂停（空格）',
                                      icon: c.playing
                                          ? Icons.pause
                                          : Icons.play_arrow,
                                      iconSize: 18,
                                      color: Colors.white,
                                      onTap: _ready ? _toggle : null,
                                    ),
                                    _MiniIconButton(
                                      tooltip: '上一集',
                                      icon: Icons.chevron_left,
                                      iconSize: 18,
                                      color: c.currentIndex > 0
                                          ? Colors.white
                                          : Colors.white38,
                                      onTap: c.currentIndex > 0
                                          ? () => c.onSelectEpisode(
                                              c.currentIndex - 1,
                                            )
                                          : null,
                                    ),
                                    _MiniIconButton(
                                      tooltip: '下一集',
                                      icon: Icons.chevron_right,
                                      iconSize: 18,
                                      color:
                                          c.currentIndex + 1 < c.episodes.length
                                          ? Colors.white
                                          : Colors.white38,
                                      onTap:
                                          c.currentIndex + 1 < c.episodes.length
                                          ? () => c.onSelectEpisode(
                                              c.currentIndex + 1,
                                            )
                                          : null,
                                    ),
                                    if (constraints.maxWidth >= 275) ...[
                                      const SizedBox(width: 2),
                                      Expanded(
                                        child: Text(
                                          '${_time(position)} / ${_time(c.duration)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: Colors.white70,
                                          ),
                                        ),
                                      ),
                                    ] else
                                      const Spacer(),
                                    _volumeButton(28),
                                    if (c.onToggleDanmaku != null &&
                                        constraints.maxWidth >= 245)
                                      _MiniIconButton(
                                        tooltip: '弹幕开关',
                                        icon: c.danmakuEnabled
                                            ? Icons.subtitles
                                            : Icons.subtitles_off,
                                        iconSize: 16,
                                        color: Colors.white,
                                        onTap: c.onToggleDanmaku,
                                      ),
                                  ],
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                )
              else
                _clearScreenExitPill(),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: ThemeData.dark(useMaterial3: true).copyWith(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xffef5038),
        brightness: Brightness.dark,
      ),
    ),
    child: ListenableBuilder(
      listenable: Listenable.merge([
        DesktopPlatform.fullscreen,
        DesktopPlatform.miniWindowMode,
      ]),
      builder: (context, _) {
        final full = DesktopPlatform.fullscreen.value;
        final mini = _inMiniWindow;
        return PopScope(
          canPop: !full && !mini && !_clearScreen,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (full) {
              unawaited(_full());
            } else if (_clearScreen) {
              _toggleClearScreen(false);
            } else if (mini) {
              unawaited(DesktopPlatform.instance.exitMiniWindow());
            }
          },
          child: Focus(
            focusNode: _playerFocus,
            autofocus: true,
            onKeyEvent: _key,
            child: Scaffold(
              backgroundColor: Colors.black,
              body: LayoutBuilder(
                builder: (context, constraints) {
                  final canDock =
                      !full &&
                      !mini &&
                      !_clearScreen &&
                      constraints.maxWidth >= 1000;
                  final docked = canDock && !_dockCollapsed;
                  // 全屏时运输条浮在画面上（官方全屏播放器同型）：非全屏仍占
                  // 固定 112 的高度，画面几何不随控件显隐跳动；全屏若也占位，
                  // 画面会被顶上去，底下留一条黑条。
                  final videoAspect = _currentVideoAspect;
                  final pictureContent = GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _toggle,
                    onDoubleTap: mini ? _toggleMiniWindow : _full,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Center(
                          child: AspectRatio(
                            aspectRatio: videoAspect,
                            child: c.child,
                          ),
                        ),
                        Positioned.fill(
                          child: Listener(
                            behavior: HitTestBehavior.translucent,
                            onPointerSignal: _onPointerSignal,
                          ),
                        ),
                        if (c.danmakuEnabled && !_clearScreen)
                          IgnorePointer(
                            child: ListenableBuilder(
                              listenable: Listenable.merge([c.danmakuChanges]),
                              builder: (context, _) => PlayletDanmakuLayer(
                                entries: c.danmaku,
                                position: _position,
                                playing: c.playing,
                                enabled: true,
                                settings: c.danmakuSettings,
                                rate: _rate,
                                landscape: true,
                              ),
                            ),
                          ),
                        if (_statisticsVisible && !_clearScreen && !mini)
                          Positioned.fill(
                            child: LayoutBuilder(
                              builder: (context, pictureConstraints) =>
                                  PlayerStatisticsOverlay(
                                    player: c.player,
                                    position: _position,
                                    duration: c.duration,
                                    playbackRate: _rate,
                                    currentIndex: c.currentIndex,
                                    episodeLabel: '第${c.currentIndex + 1}集',
                                    active: widget.routeVisible,
                                    loadSample: c.loadSample,
                                    displaySize: pictureConstraints.biggest,
                                    onClose: () => setState(
                                      () => _statisticsVisible = false,
                                    ),
                                  ),
                            ),
                          ),
                      ],
                    ),
                  );
                  if (mini) {
                    return _buildMiniPlayer(context, pictureContent);
                  }
                  final picture = _windowsHongguo || _clearScreen
                      ? Center(child: pictureContent)
                      : Center(
                          child: AspectRatio(
                            aspectRatio: 16 / 9,
                            child: pictureContent,
                          ),
                        );
                  final legacyTransport = SizedBox(
                    height: 112,
                    child: AnimatedOpacity(
                      opacity: _visible || !c.playing ? 1 : 0,
                      duration: const Duration(milliseconds: 150),
                      child: IgnorePointer(
                        ignoring: !_visible && c.playing,
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, Color(0xB3000000)],
                            ),
                          ),
                          child: StreamBuilder<Duration>(
                            stream: c.player?.positionStream,
                            initialData: c.player?.position ?? Duration.zero,
                            builder: (context, snapshot) {
                              final max = math
                                  .max(1, c.duration.inMilliseconds)
                                  .toDouble();
                              final position = snapshot.data ?? Duration.zero;
                              return Column(
                                children: [
                                  Row(
                                    children: [
                                      const SizedBox(width: 16),
                                      Text(_time(position)),
                                      Expanded(
                                        child: Slider(
                                          value:
                                              (_scrub ??
                                                      position.inMilliseconds
                                                          .toDouble())
                                                  .clamp(0, max),
                                          max: max,
                                          onChanged: _ready
                                              ? (v) =>
                                                    setState(() => _scrub = v)
                                              : null,
                                          onChangeEnd: (v) {
                                            unawaited(
                                              _seek(
                                                Duration(
                                                  milliseconds: v.round(),
                                                ),
                                              ),
                                            );
                                            setState(() => _scrub = null);
                                            _show();
                                          },
                                        ),
                                      ),
                                      Text(_time(c.duration)),
                                      const SizedBox(width: 16),
                                    ],
                                  ),
                                  Row(
                                    children: [
                                      IconButton(
                                        tooltip: '上一集',
                                        onPressed: c.currentIndex > 0
                                            ? () => c.onSelectEpisode(
                                                c.currentIndex - 1,
                                              )
                                            : null,
                                        icon: const Icon(Icons.skip_previous),
                                      ),
                                      IconButton(
                                        tooltip: '快退 10 秒',
                                        onPressed: _ready
                                            ? () => _seek(
                                                position -
                                                    const Duration(seconds: 10),
                                              )
                                            : null,
                                        icon: const Icon(Icons.replay_10),
                                      ),
                                      IconButton(
                                        tooltip: '播放 / 暂停（空格）',
                                        onPressed: _ready ? _toggle : null,
                                        icon: Icon(
                                          c.playing
                                              ? Icons.pause
                                              : Icons.play_arrow,
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '快进 10 秒',
                                        onPressed: _ready
                                            ? () => _seek(
                                                position +
                                                    const Duration(seconds: 10),
                                              )
                                            : null,
                                        icon: const Icon(Icons.forward_10),
                                      ),
                                      IconButton(
                                        tooltip: '下一集',
                                        onPressed:
                                            c.currentIndex + 1 <
                                                c.episodes.length
                                            ? () => c.onSelectEpisode(
                                                c.currentIndex + 1,
                                              )
                                            : null,
                                        icon: const Icon(Icons.skip_next),
                                      ),
                                      const Spacer(),
                                      if (c.onToggleDanmaku != null)
                                        IconButton(
                                          tooltip: '弹幕',
                                          onPressed: c.onToggleDanmaku,
                                          icon: Icon(
                                            c.danmakuEnabled
                                                ? Icons.subtitles
                                                : Icons.subtitles_off,
                                          ),
                                        ),
                                      if (c.onDanmakuSettingsChanged != null)
                                        IconButton(
                                          tooltip: '弹幕设置',
                                          onPressed: () => showDialog<void>(
                                            context: context,
                                            builder: (_) => Dialog(
                                              child: SizedBox(
                                                width: 420,
                                                child: PlayletDanmakuSettingsPanel(
                                                  settings: c.danmakuSettings,
                                                  landscape: true,
                                                  onChanged: c
                                                      .onDanmakuSettingsChanged,
                                                ),
                                              ),
                                            ),
                                          ),
                                          icon: const Icon(Icons.tune),
                                        ),
                                      IconButton(
                                        key: const ValueKey(
                                          'desktop-player-statistics',
                                        ),
                                        tooltip: '详细统计信息',
                                        onPressed: () => setState(
                                          () => _statisticsVisible =
                                              !_statisticsVisible,
                                        ),
                                        icon: const Icon(Icons.query_stats),
                                      ),
                                      _DesktopPlayerMenu(
                                        label: '倍速',
                                        items: [
                                          for (final rate
                                              in PlayerPreferences
                                                  .playbackRates)
                                            MenuItemButton(
                                              style: rate == _rate
                                                  ? ButtonStyle(
                                                      backgroundColor:
                                                          WidgetStatePropertyAll(
                                                            Theme.of(
                                                              context,
                                                            ).highlightColor,
                                                          ),
                                                    )
                                                  : null,
                                              onPressed: () {
                                                setState(() => _rate = rate);
                                                unawaited(
                                                  widget.onRateSelected(rate),
                                                );
                                              },
                                              child: Text('${rate}x'),
                                            ),
                                        ],
                                        child: Padding(
                                          padding: const EdgeInsets.all(8),
                                          child: Text('${_rate}x'),
                                        ),
                                      ),
                                      if (c.qualityVariants.isNotEmpty &&
                                          c.onQualitySelected != null)
                                        _DesktopPlayerMenu(
                                          label: '清晰度',
                                          items: [
                                            for (final variant
                                                in c.qualityVariants)
                                              MenuItemButton(
                                                onPressed: () =>
                                                    c.onQualitySelected!(
                                                      variant,
                                                    ),
                                                child: Text(variant.name),
                                              ),
                                          ],
                                          child: const Padding(
                                            padding: EdgeInsets.all(8),
                                            child: Text('清晰度'),
                                          ),
                                        ),
                                      _volumeButton(40),
                                      IconButton(
                                        tooltip: '选集',
                                        onPressed: _showCatalog,
                                        icon: const Icon(Icons.playlist_play),
                                      ),
                                      IconButton(
                                        key: const ValueKey(
                                          'desktop-player-clear-screen',
                                        ),
                                        tooltip: _clearScreen
                                            ? '退出清屏 (C / Esc)'
                                            : '清屏观看 (C)',
                                        onPressed: _toggleClearScreen,
                                        icon: PlayletClearScreenIcon(
                                          color: _clearScreen
                                              ? const Color(0xffff4b3e)
                                              : Colors.white,
                                        ),
                                      ),
                                      IconButton(
                                        key: const ValueKey(
                                          'desktop-player-mini-window',
                                        ),
                                        tooltip: '迷你窗 (M)',
                                        onPressed: _toggleMiniWindow,
                                        icon: const Icon(
                                          LucideIcons.picture_in_picture_2,
                                          size: 20,
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '全屏（F / Esc）',
                                        onPressed: _full,
                                        icon: Icon(
                                          full
                                              ? Icons.fullscreen_exit
                                              : Icons.fullscreen,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  );
                  final transport = _windowsHongguo
                      ? _hongguoTransport(full, canDock)
                      : legacyTransport;
                  if (_clearScreen) {
                    return MouseRegion(
                      onHover: (_) => _show(),
                      onEnter: (_) => _show(),
                      child: Stack(
                        key: const ValueKey(
                          'desktop-player-clear-screen-stage',
                        ),
                        fit: StackFit.expand,
                        children: [picture, _clearScreenExitPill()],
                      ),
                    );
                  }
                  return Row(
                    children: [
                      Expanded(
                        child: MouseRegion(
                          onHover: _showFromPointer,
                          onEnter: _showFromPointer,
                          child: Column(
                            children: [
                              if (!full)
                                _titleBar(docked: docked, canDock: canDock),
                              Expanded(
                                child: full
                                    ? Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          picture,
                                          Positioned(
                                            left: 0,
                                            right: 0,
                                            bottom: 0,
                                            child: _windowsHongguo
                                                ? _fullscreenTransport(
                                                    transport,
                                                  )
                                                : transport,
                                          ),
                                        ],
                                      )
                                    : picture,
                              ),
                              if (!full) transport,
                            ],
                          ),
                        ),
                      ),
                      if (docked) _catalog(docked: true),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _MiniIconButton extends StatefulWidget {
  const _MiniIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.color,
    this.iconSize = 14,
    this.hoverBackground,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final double iconSize;
  final Color? hoverBackground;
  final VoidCallback? onTap;

  @override
  State<_MiniIconButton> createState() => _MiniIconButtonState();
}

class _MiniIconButtonState extends State<_MiniIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: widget.tooltip,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 90),
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: _hovered && enabled
                    ? (widget.hoverBackground ??
                          Colors.white.withValues(alpha: 0.16))
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              alignment: Alignment.center,
              child: Icon(
                widget.icon,
                size: widget.iconSize,
                color: widget.color,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopPlayerMenu extends StatefulWidget {
  const _DesktopPlayerMenu({
    required this.label,
    required this.items,
    required this.child,
  });

  final String label;
  final List<Widget> items;
  final Widget child;

  @override
  State<_DesktopPlayerMenu> createState() => _DesktopPlayerMenuState();
}

class _DesktopPlayerMenuState extends State<_DesktopPlayerMenu> {
  EdgeInsets _reservedPadding = const EdgeInsets.all(8);

  @override
  Widget build(BuildContext context) => MenuAnchor(
    style: const MenuStyle(alignment: AlignmentDirectional.bottomStart),
    reservedPadding: _reservedPadding,
    consumeOutsideTap: true,
    menuChildren: widget.items,
    builder: (context, controller, child) => Tooltip(
      message: widget.label,
      child: InkWell(
        onTap: () {
          if (controller.isOpen) {
            controller.close();
            return;
          }
          final button = context.findRenderObject()! as RenderBox;
          final overlay =
              Overlay.of(context).context.findRenderObject()! as RenderBox;
          final top = button.localToGlobal(Offset.zero, ancestor: overlay).dy;
          final padding = MediaQuery.paddingOf(context);
          // Reserve the controls below the anchor as well as the safe area.
          // MenuAnchor flips upward and scrolls at the resulting height limit.
          setState(() {
            _reservedPadding = EdgeInsets.fromLTRB(
              padding.left + 8,
              padding.top + 8,
              padding.right + 8,
              math.max(padding.bottom + 8, overlay.size.height - top + 4),
            );
          });
          controller.open();
        },
        child: widget.child,
      ),
    ),
  );
}
