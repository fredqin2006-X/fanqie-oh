part of '../reader_page.dart';

/// Desktop-only adapters. Keep chapter navigation, audio and mutations on the
/// same reader session as the touch controls.
extension _ReaderDesktop on _ReaderPageState {
  double get _desktopPageWidth => _menuSettings
      .integer('desktopPageWidth', 1040)
      .clamp(480, 1600)
      .toDouble();
  void _setDesktopPageWidth(double value) => _changeMenuSettings(
    _menuSettings.update({'desktopPageWidth': value.round()}),
  );

  void _onDesktopShelfChanged() {
    if (mounted && _routeCurrent) _setState(() {});
  }

  static const _pinDirectory = 'desktopDirectoryPinned';
  static const _pinComments = 'desktopCommentsPinned';

  Widget _desktopPin({required bool directory}) {
    final key = directory ? _pinDirectory : _pinComments;
    final name = directory ? '目录' : '评论';
    final pinned = _menuSettings.flag(key);
    final colors = _desktopChromePalette();
    return IconButton(
      key: ValueKey(
        directory ? 'desktop-directory-pin' : 'desktop-comments-pin',
      ),
      tooltip: pinned ? '取消固定$name' : '固定$name',
      isSelected: pinned,
      style: IconButton.styleFrom(
        foregroundColor: pinned ? colors.accent : colors.muted,
        backgroundColor: pinned ? colors.hoverBackground : null,
        minimumSize: const Size.square(36),
        fixedSize: const Size.square(36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: EdgeInsets.zero,
      ),
      icon: const Icon(LucideIcons.pin, size: 17),
      selectedIcon: const Icon(LucideIcons.pin_off, size: 17),
      onPressed: () =>
          _changeMenuSettings(_menuSettings.update({key: !pinned})),
    );
  }

  // Run only after the body wins the tap. Child links, bubbles, selections
  // and scroll gestures keep their own actions. Consume only an actual close.
  bool _dismissDesktopPanels() {
    if (!isMediaDesktop) return false;
    final directory =
        _desktopDirectoryDocked && !_menuSettings.flag(_pinDirectory);
    final comments =
        _canDockDesktopComments &&
        _desktopComments != null &&
        !_menuSettings.flag(_pinComments);
    if (!directory && !comments) return false;
    if (_progressReady && !_loading) {
      _captureScrollProgress(updateTextOffset: true);
    }
    if (comments) _closeDesktopComments();
    if (directory) _setDesktopSidebarOpen(false);
    return true;
  }

  void _desktopToggleDirectory() {
    if (!mounted || !_routeCurrent) return;
    if (_canDockDesktopDirectory) {
      _toggleDesktopSidebar();
    } else {
      unawaited(_showDirectory());
    }
  }

  DesktopReaderActions _desktopActions() {
    final online = !widget.localOnly && !_readerBookIsImported;
    final loaded = !_loading && _error == null && _chapters.isNotEmpty;
    return DesktopReaderActions(
      onAction: _onDesktopAction,
      inShelf: inShelf(_shelfEntry),
      bubblesVisible: _paragraphCommentsEnabled,
      available: {
        DesktopReaderAction.theme,
        DesktopReaderAction.shelf,
        DesktopReaderAction.immersive,
        if (online) ...[
          DesktopReaderAction.download,
          DesktopReaderAction.share,
        ],
        if (!_readerBookIsImported && loaded && _paragraphCommentsAvailable)
          DesktopReaderAction.bubbles,
        if (_canOpenReaderDetails) DesktopReaderAction.details,
        if (_canRefreshCurrentOnlineChapter && !_refreshingCurrentChapter)
          DesktopReaderAction.refresh,
        if (loaded && _progressReady) ...[
          DesktopReaderAction.search,
          DesktopReaderAction.find,
          if (_chapterLayout != null) DesktopReaderAction.bookmark,
        ],
        if (loaded) ...[
          DesktopReaderAction.replace,
          DesktopReaderAction.proofread,
          if (_ideas.total > 0 && _chapterEndParagraph() != null)
            DesktopReaderAction.comments,
        ],
      },
      pinned: {
        if (_menuSettings.flag('desktopSearch', true))
          DesktopReaderAction.search,
        if (_menuSettings.flag('desktopDownload', true))
          DesktopReaderAction.download,
        if (_menuSettings.flag('desktopBubbles', true))
          DesktopReaderAction.bubbles,
        if (_menuSettings.flag('desktopShare')) DesktopReaderAction.share,
      },
      pinMini: _menuSettings.flag('desktopMini'),
    );
  }

  Future<void> _onDesktopAction(DesktopReaderAction action) async {
    if (!mounted ||
        !_routeCurrent ||
        !_desktopActions().available.contains(action)) {
      return;
    }
    switch (action) {
      case DesktopReaderAction.theme:
        _toggleNightTheme();
      case DesktopReaderAction.shelf:
        await toggleShelf(context, _shelfEntry, onMessage: _showMessage);
      case DesktopReaderAction.bubbles:
        _toggleParagraphComments();
      case DesktopReaderAction.download:
        await _showCache();
      case DesktopReaderAction.share:
        await _shareBook();
      case DesktopReaderAction.details:
        await _openReaderDetails();
      case DesktopReaderAction.refresh:
        await _refreshCurrentOnlineChapter();
      case DesktopReaderAction.bookmark:
        await _addCurrentBookmark();
      case DesktopReaderAction.comments:
        await _showIdeas(focusParaIndex: _chapterEndParagraph());
      case DesktopReaderAction.search:
        await _showFullSearch();
      case DesktopReaderAction.find:
        await _showFind();
      case DesktopReaderAction.replace:
        await _showTextReplacement();
      case DesktopReaderAction.proofread:
        await _showAiPanel();
      case DesktopReaderAction.immersive:
        await _enterDesktopImmersion();
    }
  }

  // Hide the panels in layout only. Their open state, pin choices and the
  // active discussion still belong to this reader session.
  Future<void> _enterDesktopImmersion() async {
    if (_desktopImmersive || DesktopPlatform.isMiniWindow) return;
    final fullscreen = DesktopPlatform.fullscreen.value;
    _captureScrollProgress(updateTextOffset: true);
    _desktopImmersion = (fullscreen: fullscreen, controls: _controlsVisible);
    DesktopPlatform.fullscreen.addListener(_desktopFullscreenListener);
    _desktopHover.value = false;
    _desktopFocusNode.requestFocus();
    _setControlsVisible(false);
    if (!fullscreen) await DesktopPlatform.instance.setFullscreen(true);
  }

  void _syncDesktopImmersion() {
    if (mounted && !DesktopPlatform.fullscreen.value) {
      _exitDesktopImmersion(windowExited: true);
    }
  }

  void _exitDesktopImmersion({bool windowExited = false}) {
    final origin = _desktopImmersion;
    if (origin == null) return;
    _captureScrollProgress(updateTextOffset: true);
    _desktopImmersion = null;
    _desktopExitHint?.cancel();
    _desktopExitHint = null;
    DesktopPlatform.fullscreen.removeListener(_desktopFullscreenListener);
    _desktopHover.value = false;
    _setControlsVisible(origin.controls);
    if (_routeCurrent) _desktopFocusNode.requestFocus();
    if (!windowExited && !origin.fullscreen) {
      unawaited(DesktopPlatform.instance.setFullscreen(false));
    }
  }

  void _showDesktopExitHint() {
    _desktopExitHint?.cancel();
    _setState(() {
      _desktopExitHint = Timer(const Duration(seconds: 3), () {
        if (mounted) _setState(() => _desktopExitHint = null);
      });
    });
  }

  Widget _desktopExitButton() {
    final colors = _desktopChromePalette();
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Material(
          color: colors.barBackground,
          shape: StadiumBorder(side: BorderSide(color: colors.border)),
          child: Tooltip(
            message: '退出沉浸阅读 (Esc)',
            child: TextButton.icon(
              key: const ValueKey('desktop-reader-exit-immersive'),
              onPressed: _exitDesktopImmersion,
              style: TextButton.styleFrom(foregroundColor: colors.ink),
              icon: const Icon(LucideIcons.minimize, size: 16),
              label: const Text('退出沉浸'),
            ),
          ),
        ),
      ),
    );
  }

  Widget _desktopDivider(
    DesktopReaderLayout layout,
    double top,
    double viewportWidth, {
    required bool directory,
  }) {
    final width = directory ? layout.directoryWidth : layout.commentsWidth;
    final min = directory
        ? DesktopReaderLayout.minDirectory
        : DesktopReaderLayout.minComments;
    final max = directory
        ? DesktopReaderLayout.maxDirectory
        : DesktopReaderLayout.maxComments;
    final maxWidth = math.min(
      max,
      width +
          math.max(
            0.0,
            viewportWidth -
                layout.directoryWidth -
                layout.commentsWidth -
                DesktopReaderLayout.minText,
          ),
    );
    return Positioned(
      top: top,
      bottom: 0,
      left: directory ? width - 4 : null,
      right: directory ? null : width - 4,
      width: 8,
      child: DesktopReaderDivider(
        key: ValueKey(
          directory ? 'desktop-directory-divider' : 'desktop-comments-divider',
        ),
        label: directory ? '调整目录宽度' : '调整评论宽度',
        color: _desktopChromePalette().accent,
        minimum: directory ? min - width : width - maxWidth,
        maximum: directory ? maxWidth - width : width - min,
        onDelta: (delta) {
          final next = (width + (directory ? delta : -delta))
              .clamp(min, maxWidth)
              .round();
          if (next == width) return;
          _changeMenuSettings(
            _menuSettings.update({
              (directory ? 'desktopDirectoryWidth' : 'desktopCommentsWidth'):
                  next,
            }),
          );
        },
      ),
    );
  }

  // Keyboard shortcuts have no hit test of their own. Check the current
  // viewport as panels can open or resize without a pointer movement.
  bool _desktopFontKey(LogicalKeyboardKey key, HardwareKeyboard keyboard) {
    if (!keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    final delta = switch (key) {
      LogicalKeyboardKey.equal ||
      LogicalKeyboardKey.add ||
      LogicalKeyboardKey.numpadAdd => 1,
      LogicalKeyboardKey.minus || LogicalKeyboardKey.numpadSubtract => -1,
      LogicalKeyboardKey.digit0 || LogicalKeyboardKey.numpad0 => 0,
      _ => null,
    };
    if (delta == null || (keyboard.isShiftPressed && delta != 1)) return false;
    if (_desktopPointer case final position?) {
      final box = _viewportKey.currentContext?.findRenderObject();
      if (box is! RenderBox ||
          !box.hasSize ||
          !box.size.contains(box.globalToLocal(position))) {
        return false;
      }
    }
    return _adjustDesktopFont(delta);
  }

  bool _adjustDesktopFont(int delta) {
    if (!_routeCurrent ||
        !_preferencesReady ||
        _loading ||
        _error != null ||
        _readerPanelOpen ||
        _ideasSheetOpen ||
        _findSheetOpen ||
        _progressPreviewActive ||
        _settingsPreviewActive) {
      return false;
    }
    final size = delta == 0
        ? ReaderPreferences.defaultFontSize
        : ReaderPreferences.snapFontSize(_preferences.fontSize + delta);
    _desktopFontHint?.cancel();
    _desktopFontHint = Timer(const Duration(milliseconds: 850), () {
      if (!mounted) return;
      _setState(() => _desktopFontHint = null);
      unawaited(_savePreferences(applyKeepScreenOn: false));
    });
    if (size != _preferences.fontSize) {
      _previewPreferences(
        _preferences.copyWith(fontSize: size),
        desktopFontChange: true,
      );
    } else {
      _setState(() {});
    }
    return true;
  }

  // Register before the scrollable below us, including at the font limits.
  // A translucent listener still lets ordinary wheel events and taps through.
  void _desktopFontWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    final keys = HardwareKeyboard.instance;
    if (!keys.isControlPressed ||
        keys.isAltPressed ||
        keys.isMetaPressed ||
        keys.isShiftPressed) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      _adjustDesktopFont(event.scrollDelta.dy < 0 ? 1 : -1);
    });
  }

  Widget _desktopFontIndicator() {
    final colors = _desktopChromePalette();
    return IgnorePointer(
      child: Center(
        child: Material(
          color: colors.barBackground,
          shape: StadiumBorder(side: BorderSide(color: colors.border)),
          elevation: 2,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Text(
              '字号 ${_preferences.fontSize.round()}',
              style: TextStyle(color: colors.ink, fontSize: 16),
            ),
          ),
        ),
      ),
    );
  }

  void _desktopMouseMove(PointerHoverEvent event, double height) {
    if (_desktopImmersive) return;
    _desktopHover.value =
        event.localPosition.dy >= height - (_desktopHover.value ? 58 : 48);
  }

  bool get _desktopDockFixed =>
      !_desktopImmersive &&
      !_menuSettings.flag('desktopAutoHide', true) &&
      !DesktopPlatform.fullscreen.value;

  Widget _desktopDock(ReaderThemePreset preset) {
    return ValueListenableBuilder<bool>(
      valueListenable: _desktopHover,
      builder: (context, hover, _) {
        if (_settingsPreviewActive ||
            !(_desktopDockFixed ||
                hover ||
                _desktopListeningMenuOpen ||
                _controlsVisible ||
                _desktopSeek != null ||
                _progressPreviewActive)) {
          return const SizedBox.shrink();
        }
        final palette = preset.paletteOf(context);
        return Material(
          key: _bottomControlsKey,
          color: palette.panelColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(15)),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            key: const ValueKey('desktop-reader-dock'),
            height: 48,
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.15,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final small = width < 780;
                  final labels = _menuSettings.text('desktopLabels', 'auto');
                  final show =
                      labels != 'icons' &&
                      width >= (labels == 'always' ? 550 : 610);
                  final pad = width < 410
                      ? 5.0
                      : small
                      ? 9.0
                      : 15.0;
                  Widget button(
                    String id,
                    String tooltip,
                    IconData? icon,
                    VoidCallback? onTap, {
                    String? label,
                    bool selected = false,
                  }) {
                    final color = onTap == null
                        ? palette.mutedTextColor.withValues(alpha: .48)
                        : selected
                        ? palette.accentColor
                        : palette.textColor;
                    return Tooltip(
                      message: tooltip,
                      child: InkWell(
                        key: ValueKey('desktop-reader-$id'),
                        borderRadius: BorderRadius.circular(9),
                        onTap: onTap,
                        child: Container(
                          height: 40,
                          padding: EdgeInsets.symmetric(horizontal: pad),
                          alignment: Alignment.center,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (icon == null)
                                Text(
                                  'Aa',
                                  style: TextStyle(
                                    fontSize: 19,
                                    color: color,
                                    fontWeight: FontWeight.w600,
                                  ),
                                )
                              else
                                Icon(icon, size: 20, color: color),
                              if (show && label != null) ...[
                                const SizedBox(width: 6),
                                Text(
                                  label,
                                  style: TextStyle(fontSize: 14, color: color),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  }

                  final auto = _autoRead.isActive;
                  final ready = !_loading && _error == null && _progressReady;
                  final controls = <String, Widget>{
                    'auto': button(
                      'auto',
                      auto ? '停止自动阅读' : '自动阅读',
                      auto ? LucideIcons.circle_pause : LucideIcons.circle_play,
                      ready || auto ? _toggleAutoTurn : null,
                      selected: auto,
                      label: auto
                          ? '停止'
                          : small
                          ? '自动'
                          : '自动阅读',
                    ),
                    'listen': ReaderAudioBridge.buildClassicMenu(
                      context,
                      bookId: widget.bookId,
                      builder: (hasPlayback, onToggle) {
                        final session = ListeningSession.instance;
                        final playing =
                            hasPlayback &&
                            session.matchesBook(widget.bookId) &&
                            session.playing;
                        final canStart =
                            ready &&
                            _supportsReaderListening &&
                            !_openingListening;
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            button(
                              'listen',
                              hasPlayback
                                  ? (playing ? '暂停听书' : '继续听书')
                                  : '从当前页播放',
                              playing
                                  ? LucideIcons.circle_pause
                                  : LucideIcons.headphones,
                              hasPlayback
                                  ? onToggle
                                  : canStart
                                  ? () => _openListening(
                                      fromPage: true,
                                      keepControls: true,
                                    )
                                  : null,
                              label: playing
                                  ? '暂停'
                                  : hasPlayback
                                  ? '继续'
                                  : '听书',
                              selected: playing,
                            ),
                            _desktopListeningMenu(
                              preset,
                              hasPlayback,
                              canStart,
                            ),
                          ],
                        );
                      },
                    ),
                    'style': Builder(
                      builder: (anchor) => button(
                        'style',
                        '快速排版',
                        null,
                        () => _showDesktopQuickLayout(anchor),
                      ),
                    ),
                    'settings': button(
                      'settings',
                      '阅读设置',
                      LucideIcons.settings,
                      () => _showDesktopSettings(),
                      label: !small || labels == 'always' ? '设置' : null,
                    ),
                  };
                  final order = {
                    ..._menuSettings.strings('desktopOrder'),
                    ...controls.keys,
                  };
                  return Padding(
                    padding: EdgeInsets.symmetric(horizontal: small ? 5 : 10),
                    child: Row(
                      children: [
                        button(
                          'prev',
                          '上一章',
                          LucideIcons.chevron_first,
                          _index > 0 && !_loading ? _prev : null,
                        ),
                        if (width >= 330)
                          Expanded(
                            child: ListenableBuilder(
                              listenable: _scrollController,
                              builder: (context, _) => SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 3.5,
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 8,
                                    elevation: 0,
                                  ),
                                  trackShape:
                                      const RoundedRectSliderTrackShape(),
                                  activeTrackColor: palette.accentColor,
                                  thumbColor: palette.accentColor,
                                  activeTickMarkColor: Colors.transparent,
                                  inactiveTickMarkColor: palette.mutedTextColor
                                      .withValues(alpha: .28),
                                ),
                                child: _readerPageProgressControl(
                                  preset,
                                  desktop: true,
                                ),
                              ),
                            ),
                          )
                        else
                          const Spacer(),
                        button(
                          'next',
                          '下一章',
                          LucideIcons.chevron_last,
                          _index < _chapters.length - 1 && !_loading
                              ? _next
                              : null,
                        ),
                        SizedBox(
                          height: 21,
                          child: VerticalDivider(
                            width: small ? 5 : 15,
                            color: palette.borderColor,
                          ),
                        ),
                        for (final id in order)
                          if (controls.containsKey(id)) controls[id]!,
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _desktopListeningMenu(
    ReaderThemePreset preset,
    bool hasPlayback,
    bool canStart,
  ) {
    final palette = preset.paletteOf(context);
    PopupMenuItem<String> item(
      String value,
      IconData icon,
      String label, {
      bool enabled = true,
    }) => PopupMenuItem(
      value: value,
      enabled: enabled,
      child: AppMenuLabel(icon, label),
    );
    return AppPopupMenuButton<String>(
      key: const ValueKey('desktop-reader-listen-more'),
      tooltip: '听书选项',
      // Entering the popup ends the dock hover. Keep its trigger mounted
      // until selection or dismissal, even when controls are auto-hidden.
      onOpenChanged: (open) {
        if (mounted) _setState(() => _desktopListeningMenuOpen = open);
      },
      eink: preset.isEink,
      color: palette.panelColor,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: palette.borderColor),
        borderRadius: BorderRadius.circular(12),
      ),
      itemBuilder: (_) => [
        if (hasPlayback)
          item('page', LucideIcons.book_open, '从当前页播放', enabled: canStart)
        else
          item('resume', LucideIcons.clock, '继续上次听书', enabled: canStart),
        const PopupMenuDivider(),
        item('engine', LucideIcons.headphones, '听书方式'),
        item('settings', LucideIcons.settings, '听书设置'),
      ],
      onSelected: (value) async {
        if (!mounted) return;
        switch (value) {
          case 'page':
            await _openListening(fromPage: true, keepControls: true);
          case 'resume':
            await _openListening();
          case 'engine':
            await _chooseDesktopListeningEngine();
          case 'settings':
            await _showDesktopSettings(section: 2);
        }
      },
      child: SizedBox(
        width: 25,
        height: 40,
        child: Icon(
          LucideIcons.chevron_down,
          size: 16,
          color: palette.textColor,
        ),
      ),
    );
  }
}

class _DesktopRevealBar extends StatefulWidget {
  const _DesktopRevealBar({required this.controls, required this.child});
  final bool controls;
  final Widget child;
  @override
  State<_DesktopRevealBar> createState() => _DesktopRevealBarState();
}

class _DesktopRevealBarState extends State<_DesktopRevealBar> {
  bool hover = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
    opaque: false,
    onEnter: (_) => setState(() => hover = true),
    onExit: (_) => setState(() => hover = false),
    child: hover || widget.controls ? widget.child : const SizedBox.expand(),
  );
}
