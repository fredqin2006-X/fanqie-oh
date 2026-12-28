part of '../reader_page.dart';

/// Reader scaffold: desktop chrome, surface, toolbar and error view.
extension _ReaderPageBuild on _ReaderPageState {
  Widget _buildReadingBackground(BuildContext context) {
    final bgBypassed = _effectivePreset.isEink || _effectivePreset.isOled;
    final isBuiltInTexture =
        !bgBypassed && _displayPreferences.activeBackgroundType == 1;
    final rawPath = bgBypassed ? '' : _displayPreferences.activeBackgroundPath;
    final resolvedPath = isBuiltInTexture
        ? (ReaderBackgroundTextures.resolveAssetPath(rawPath) ?? '')
        : rawPath;
    final hasImage =
        !bgBypassed &&
        (_displayPreferences.activeBackgroundType > 0 ||
            _displayPreferences.useCustomImage) &&
        resolvedPath.isNotEmpty;
    final alpha = _displayPreferences.backgroundImageAlpha;
    final overlay = _displayPreferences.useCustomImage
        ? _preferences.customImageOverlayOpacity
        : 0.0;
    // When paper and fallback are the same, fade just the image. A package
    // backdrop or an overlay requires compositing the layers together.
    final fadeImage =
        hasImage &&
        alpha < 1 &&
        overlay == 0 &&
        ThemeColors.of(context) == null;
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(
          // Preserve the opaque reader paper beneath partially transparent
          // reader-owned images/textures. Package backdrops paint their own veil.
          color: hasImage
              ? _effectivePreset.backgroundColor
              : _contentBackgroundColor,
        ),
        if (!_effectivePreset.isEink)
          const ThemeBackdrop(child: SizedBox.expand()),
        if (hasImage)
          Opacity(
            opacity: fadeImage ? 1 : alpha,
            child: ReaderCustomBackground(
              path: resolvedPath,
              imageAlpha: fadeImage ? alpha : 1,
              isAsset: isBuiltInTexture,
              fallbackColor: _effectivePreset.backgroundColor,
              overlayMode: _preferences.customImageOverlayMode,
              overlayOpacity: overlay,
              lightText:
                  _displayPreferences.effectiveTextColor.computeLuminance() >
                  0.4,
              onError: _onCustomBackgroundImageError,
            ),
          ),
      ],
    );
  }

  Widget _buildPageBackground(BuildContext context) => Flow(
    delegate: _ReaderBackgroundCrop(
      backgroundSize: _readingBackgroundSize,
      backgroundKey: _readingBackgroundKey,
      viewportKey: _viewportKey,
    ),
    children: [_buildReadingBackground(context)],
  );

  void _onCustomBackgroundImageError() {
    if (!mounted || !_preferences.useCustomImage) return;
    _preferencesDirty = true;
    _setState(() {
      _preferences = _preferences.copyWith(
        useCustomImage: false,
        clearCustomImagePath: true,
        clearCustomBackground: true,
      );
    });
    unawaited(_savePreferences());
  }

  ({
    bool isDark,
    bool isEink,
    Color barBackground,
    Color surface,
    Color hoverBackground,
    Color border,
    Color ink,
    Color muted,
    Color accent,
  })
  _desktopChromePalette() {
    final preset = _effectivePreset;
    final bg = _effectiveBackgroundColor;
    if (preset.isEink) {
      return (
        isDark: false,
        isEink: true,
        barBackground: Colors.white,
        surface: Colors.white,
        hoverBackground: Colors.black.withValues(alpha: 0.08),
        border: Colors.black,
        ink: Colors.black,
        muted: Colors.black,
        accent: Colors.black,
      );
    }
    if (preset.isOled) {
      return (
        isDark: true,
        isEink: false,
        barBackground: preset.paletteOf(context).panelColor,
        surface: preset.paletteOf(context).fieldColor,
        hoverBackground: const Color(0xFF1F1F23),
        border: preset.paletteOf(context).borderColor,
        ink: preset.paletteOf(context).textColor,
        muted: preset.paletteOf(context).mutedTextColor,
        accent: preset.paletteOf(context).accentColor,
      );
    }
    final customBg = _displayPreferences.customBackgroundColor != null;
    final isDarkSurface = preset.isDark || bg.computeLuminance() <= 0.179;
    if (isDarkSurface) {
      final ink = customBg && !preset.isDark
          ? const Color(0xFFD6D6D6)
          : preset.paletteOf(context).textColor;
      return (
        isDark: true,
        isEink: false,
        barBackground: Color.alphaBlend(ink.withValues(alpha: 0.04), bg),
        surface: Color.alphaBlend(ink.withValues(alpha: 0.08), bg),
        hoverBackground: ink.withValues(alpha: 0.09),
        border: ink.withValues(alpha: 0.11),
        ink: ink,
        muted: ink.withValues(alpha: 0.65),
        accent: customBg && !preset.isDark
            ? ReaderThemePreset.dark.accentColor
            : preset.paletteOf(context).accentColor,
      );
    }
    final ink = customBg
        ? const Color(0xFF292724)
        : preset.paletteOf(context).textColor;
    return (
      isDark: false,
      isEink: false,
      barBackground: Color.alphaBlend(ink.withValues(alpha: 0.03), bg),
      surface: Color.alphaBlend(const Color(0x80FFFFFF), bg),
      hoverBackground: ink.withValues(alpha: 0.06),
      border: ink.withValues(alpha: 0.11),
      ink: ink,
      muted: ink.withValues(alpha: 0.62),
      accent: preset.paletteOf(context).accentColor,
    );
  }

  void _syncDesktopShell({
    bool? canToggleSidebar,
    bool? canToggleFullscreen,
    bool? canToggleMiniWindow,
  }) {
    if (!isMediaDesktop) return;
    if (canToggleSidebar != null) {
      _desktopCanToggleSidebar = canToggleSidebar;
    }
    if (canToggleFullscreen != null) {
      _desktopCanToggleFullscreen = canToggleFullscreen;
    }
    if (canToggleMiniWindow != null) {
      _desktopCanToggleMiniWindow = canToggleMiniWindow;
    }
    if (!isWindowsDesktop) return;
    if (!_ownsDesktopShell) {
      DesktopShellState.clearReaderChrome(_desktopShellOwner);
      return;
    }
    DesktopShellState.setReaderChrome(_desktopChrome());
  }

  DesktopReaderChrome _desktopChrome() {
    final colors = _desktopChromePalette();
    return DesktopReaderChrome(
      owner: _desktopShellOwner,
      title: widget.title,
      isDark: colors.isDark,
      isEink: colors.isEink,
      barBackground: colors.barBackground,
      surface: colors.surface,
      hoverBackground: colors.hoverBackground,
      border: colors.border,
      ink: colors.ink,
      muted: colors.muted,
      accent: colors.accent,
      canToggleSidebar: _desktopCanToggleSidebar,
      sidebarOpen: _desktopDirectoryDocked,
      canToggleFullscreen: _desktopCanToggleFullscreen,
      canToggleMiniWindow: _desktopCanToggleMiniWindow,
      onToggleSidebar: _desktopToggleDirectory,
      onToggleMiniWindow: _toggleReaderMiniWindow,
      actions: _desktopActions(),
    );
  }

  void _toggleReaderMiniWindow() {
    unawaited(() async {
      await DesktopPlatform.instance.toggleMiniWindow(
        DesktopMiniWindowMode.reader,
      );
      if (mounted) _desktopFocusNode.requestFocus();
    }());
  }

  KeyEventResult _handleDesktopKeyEvent(
    FocusNode node,
    KeyEvent event, {
    required bool canDockSidebar,
    required bool fullscreen,
    required bool miniWindow,
  }) {
    if (_handleFindShortcut(node, event) == KeyEventResult.handled) {
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (!_routeCurrent || _findSheetOpen) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    final noModifiers =
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed;

    if (isMediaDesktop &&
        key == LogicalKeyboardKey.keyB &&
        keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed) {
      if (miniWindow || _desktopImmersive) {
        unawaited(_showDirectory());
      } else if (canDockSidebar) {
        _toggleDesktopSidebar();
      } else if (!fullscreen) {
        unawaited(_showDirectory());
      }
      return KeyEventResult.handled;
    }
    if (isMediaDesktop &&
        key == LogicalKeyboardKey.keyM &&
        keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed) {
      _toggleReaderMiniWindow();
      return KeyEventResult.handled;
    }
    if (FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<EditableText>() !=
        null) {
      return KeyEventResult.ignored;
    }
    if (_desktopFontKey(key, keyboard)) return KeyEventResult.handled;
    if (_handleMouseSelectionKey(event)) return KeyEventResult.handled;
    if (_desktopImmersive &&
        noModifiers &&
        (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.f11)) {
      _exitDesktopImmersion();
      return KeyEventResult.handled;
    }
    if (keyboard.isAltPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed &&
        (key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.arrowRight)) {
      return _travelDesktopHistory(
            forward: key == LogicalKeyboardKey.arrowRight,
          )
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (isMediaDesktop && key == LogicalKeyboardKey.f11 && noModifiers) {
      unawaited(DesktopPlatform.instance.setFullscreen(!fullscreen));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (_desktopComments != null && _canDockDesktopComments) {
        _closeDesktopComments();
        return KeyEventResult.handled;
      }
      if (fullscreen) {
        unawaited(DesktopPlatform.instance.setFullscreen(false));
        return KeyEventResult.handled;
      }
      if (miniWindow) {
        unawaited(DesktopPlatform.instance.exitMiniWindow());
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.space &&
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isMetaPressed) {
      if (_selection != null) _closeSelectionBar(clearSelection: true);
      if (_controlsVisible) _setControlsVisible(false);
      _takeOverListening();
      unawaited(_turnPage(keyboard.isShiftPressed ? -1 : 1, fromKey: true));
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.arrowRight ||
            key == LogicalKeyboardKey.pageDown) &&
        noModifiers) {
      _takeOverListening();
      unawaited(_turnPage(1, fromKey: true));
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.arrowLeft ||
            key == LogicalKeyboardKey.pageUp) &&
        noModifiers) {
      _takeOverListening();
      unawaited(_turnPage(-1, fromKey: true));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _buildReader(BuildContext context) {
    if (!isMediaDesktop) {
      if (!TabletLayout.activeOf(context)) return _buildReaderSurface(context);
      final viewport = MediaQuery.sizeOf(context);
      final spread =
          _paged && _displayPreferences.columnMode.resolveColumns(viewport) > 1;
      return ColoredBox(
        color: _effectiveBackgroundColor,
        child: TabletLayout.centered(
          context,
          maxWidth: spread ? 1360 : 760,
          child: _buildReaderSurface(context),
        ),
      );
    }
    final chromeColors = _desktopChromePalette();
    final hasFrame = DesktopShellScope.hasFrameOf(context);
    final desktop = ListenableBuilder(
      listenable: Listenable.merge([
        DesktopPlatform.fullscreen,
        DesktopPlatform.miniWindowMode,
      ]),
      builder: (context, _) {
        final fullscreen =
            DesktopPlatform.fullscreen.value || _desktopImmersive;
        final miniWindow =
            DesktopPlatform.miniWindowMode.value ==
            DesktopMiniWindowMode.reader;
        return LayoutBuilder(
          builder: (context, bounds) {
            final ownBar =
                !miniWindow && !fullscreen && !(hasFrame && isWindowsDesktop);
            final top = miniWindow ? 32.0 : (ownBar ? 52.0 : 0.0);
            final view = Size(
              bounds.maxWidth,
              math.max(0, bounds.maxHeight - top),
            );
            final columns = _displayPreferences.columnMode;
            final layout = DesktopReaderLayout.resolve(
              view: view,
              directory:
                  !fullscreen && !miniWindow && _preferences.desktopSidebarOpen,
              comments:
                  !miniWindow && !_desktopImmersive && _desktopComments != null,
              directoryWidth: _menuSettings
                  .integer('desktopDirectoryWidth', 272)
                  .toDouble(),
              commentsWidth: _menuSettings
                  .integer('desktopCommentsWidth', 416)
                  .toDouble(),
              pageWidth: _desktopPageWidth,
              spreadAt: (size) =>
                  !miniWindow && _paged && columns.resolveColumns(size) > 1,
              protectSpread: columns == ReaderColumnMode.auto,
            );
            _canDockDesktopComments =
                !miniWindow && !_desktopImmersive && layout.canDockComments;
            _desktopDirectoryDocked = layout.directoryWidth > 0;
            final canDockSidebar =
                !fullscreen && !miniWindow && layout.canDockDirectory;
            _canDockDesktopDirectory = canDockSidebar;
            _syncDesktopShell(
              canToggleSidebar: !miniWindow,
              canToggleFullscreen: !miniWindow,
              canToggleMiniWindow: !fullscreen && !miniWindow,
            );
            Widget titleBar() => DesktopReaderTopBar(
              chrome: _desktopChrome(),
              onBack: () => Navigator.of(context).pop(),
            );
            return ColoredBox(
              color: _effectiveBackgroundColor,
              child: Focus(
                focusNode: _desktopFocusNode,
                autofocus: true,
                onKeyEvent: (node, event) => _handleDesktopKeyEvent(
                  node,
                  event,
                  canDockSidebar: canDockSidebar,
                  fullscreen: fullscreen,
                  miniWindow: miniWindow,
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Keep this subtree mounted while docking or resizing a panel.
                    Positioned(
                      key: const ValueKey('desktop-reader-page'),
                      top: top,
                      bottom: 0,
                      left: layout.left,
                      width: layout.width,
                      child: MouseRegion(
                        onHover: (e) => _desktopMouseMove(e, view.height),
                        onExit: (_) => _desktopHover.value = false,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Listener(
                              onPointerDown: (event) {
                                if (event.kind != PointerDeviceKind.mouse) {
                                  return;
                                }
                                if (event.buttons == kBackMouseButton ||
                                    event.buttons == kForwardMouseButton) {
                                  _travelDesktopHistory(
                                    forward:
                                        event.buttons == kForwardMouseButton,
                                  );
                                }
                              },
                              onPointerSignal: _desktopScroll,
                              child: _buildReaderSurface(context),
                            ),
                            if (!miniWindow &&
                                !_desktopImmersive &&
                                _desktopReturnTimer != null &&
                                _desktopBack.isNotEmpty &&
                                !_loading)
                              _desktopReturnChip(),
                            Positioned.fill(
                              child: IgnorePointer(
                                child: ValueListenableBuilder<double>(
                                  valueListenable:
                                      DesktopPlatform.readerBrightness,
                                  builder: (_, brightness, _) => ColoredBox(
                                    color: Colors.black.withValues(
                                      alpha: 1 - brightness,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_desktopDirectoryDocked)
                      Positioned(
                        top: top,
                        bottom: 0,
                        left: 0,
                        width: layout.directoryWidth,
                        child: DesktopChapterSidebar(
                          key: const ValueKey('reader-desktop-chapter-sidebar'),
                          width: layout.directoryWidth,
                          chapters: _chapters,
                          currentIndex: _index,
                          backgroundColor: chromeColors.barBackground,
                          borderColor: chromeColors.border,
                          textColor: chromeColors.ink,
                          mutedColor: chromeColors.muted,
                          accentColor: chromeColors.accent,
                          inputFillColor: chromeColors.surface,
                          hoverColor: chromeColors.hoverBackground,
                          eink: chromeColors.isEink,
                          collapseTooltip: '收起目录 (Ctrl+B)',
                          onCollapse: () => _setDesktopSidebarOpen(false),
                          onSelected: (index) {
                            FocusManager.instance.primaryFocus?.unfocus();
                            _desktopFocusNode.requestFocus();
                            unawaited(
                              _jumpToChapterId(_chapters[index].itemId),
                            );
                          },
                          content: _desktopTocContent(),
                        ),
                      ),
                    if (layout.commentsWidth > 0)
                      Positioned(
                        top: top,
                        bottom: 0,
                        right: 0,
                        width: layout.commentsWidth,
                        child: _buildDesktopComments(),
                      ),
                    if (_desktopDirectoryDocked)
                      _desktopDivider(layout, top, view.width, directory: true),
                    if (layout.commentsWidth > 0)
                      _desktopDivider(
                        layout,
                        top,
                        view.width,
                        directory: false,
                      ),
                    if (miniWindow)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: top,
                        child: _ReaderMiniWindowBar(
                          title: _displayChapterTitle.trim().isNotEmpty
                              ? _displayChapterTitle
                              : widget.title,
                          barBackground: chromeColors.barBackground,
                          border: chromeColors.border,
                          hoverBackground: chromeColors.hoverBackground,
                          ink: chromeColors.ink,
                          muted: chromeColors.muted,
                          accent: chromeColors.accent,
                          eink: chromeColors.isEink,
                          onRestore: () => unawaited(
                            DesktopPlatform.instance.exitMiniWindow(),
                          ),
                        ),
                      ),
                    if (ownBar)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: top,
                        child: titleBar(),
                      ),
                    if (fullscreen && !miniWindow)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: 52,
                        child: _DesktopRevealBar(
                          controls: _desktopImmersive
                              ? _desktopExitHint != null
                              : _controlsVisible,
                          child: _desktopImmersive
                              ? _desktopExitButton()
                              : titleBar(),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    void trackPointer(PointerEvent event) {
      if (event.kind == PointerDeviceKind.mouse) {
        _desktopPointer = event.position;
      }
    }

    return MouseRegion(
      onEnter: trackPointer,
      onHover: trackPointer,
      onExit: (_) => _desktopPointer = null,
      // A pressed mouse sends move/up events instead of hover events.
      child: Listener(
        onPointerDown: trackPointer,
        onPointerMove: trackPointer,
        onPointerUp: trackPointer,
        child: desktop,
      ),
    );
  }

  Widget? _buildReaderHeader(
    BuildContext context,
    ReaderThemePreset preset, {
    String? chapterTitle,
    int? chapterIndex,
    int? chapterCount,
    int? pageIndex,
    int? pageCount,
    double? progress,
    bool interactive = true,
  }) {
    if (_desktopImmersive) return null;
    if (readerHasConfiguredTips(_preferences.style)) {
      return _configuredTips(
        header: true,
        chapterTitle: chapterTitle,
        chapterIndex: chapterIndex,
        chapterCount: chapterCount,
        pageIndex: pageIndex,
        pageCount: pageCount,
        progress: progress,
        interactive: interactive,
      );
    }
    if (_preferences.readingInfoMode == ReaderInfoMode.detailed) {
      final header = Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: preset.paletteOf(context).mutedTextColor,
                  fontSize: 11,
                ),
              ),
            ),
            const SizedBox(width: 16),
            Flexible(
              child: Text(
                chapterTitle ?? _displayChapterTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(
                  color: preset.paletteOf(context).mutedTextColor,
                  fontSize: 11,
                ),
              ),
            ),
          ],
        ),
      );
      if (!interactive) return header;
      return GestureDetector(
        onTap: _toggleControls,
        behavior: HitTestBehavior.opaque,
        child: header,
      );
    }
    return null;
  }

  Widget? _buildReaderFooter(
    BuildContext context,
    ReaderThemePreset preset, {
    Widget? player,
    String? chapterTitle,
    int? chapterIndex,
    int? chapterCount,
    int? pageIndex,
    int? pageCount,
    double? progress,
    bool includeKeys = true,
  }) {
    if (_desktopImmersive) return null;
    if (readerHasConfiguredTips(_preferences.style)) {
      return _configuredTips(
        header: false,
        player: player,
        chapterTitle: chapterTitle,
        chapterIndex: chapterIndex,
        chapterCount: chapterCount,
        pageIndex: pageIndex,
        pageCount: pageCount,
        progress: progress,
        interactive: includeKeys,
      );
    }
    if (_preferences.showReadingInfo) {
      return ReaderStatusBar(
        playerControl: player,
        key: includeKeys ? const ValueKey('reader-status-bar') : null,
        includeKeys: includeKeys,
        preset: preset,
        compact: _preferences.readingInfoMode == ReaderInfoMode.compact,
        showProgress: !_controlsVisible,
        status: _deviceStatus,
        progress: progress ?? _chapterProgress(),
        chapterIndex: chapterIndex ?? _index,
        chapterCount: chapterCount ?? _chapters.length,
        paged: _paged,
        pageIndex: pageIndex,
        pageCount: pageCount,
      );
    }
    return null;
  }

  ReaderPageChromeSnapshot _chromeSnapshotForPage(
    ReaderChapterLayout layout,
    int pageIndex,
  ) {
    final pages = layout.pages;
    final clamped = pages.isEmpty ? 0 : pageIndex.clamp(0, pages.length - 1);
    return ReaderPageChromeSnapshot(
      chapterTitle: _displayChapterTitle,
      chapterIndex: _index,
      chapterCount: _chapters.length,
      pageIndex: pages.isEmpty ? null : clamped,
      pageCount: pages.length,
      progress: _pagedProgressFor(layout, clamped),
    );
  }

  Widget _buildFullPageBody(
    BuildContext context,
    ReaderThemePreset preset,
    ReaderChapterLayout layout,
    int index,
  ) {
    if (index >= layout.pages.length) {
      return _index == _chapters.length - 1
          ? _buildChapterEndPage(preset)
          : const SizedBox.shrink();
    }
    final content = ReaderPageContent(
      page: layout.pages[index],
      spec: layout.spec,
      imageProviderFactory: widget.imageProviderFactory,
    );
    final bookmarked =
        AppUiScope.isClassic(context) &&
        _bookmarkedPagesFor(layout).contains(index);
    if (!bookmarked) return content;
    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        ReaderBookmarkRibbon(
          color: preset.paletteOf(context).selectionAccentColor,
          textInset: layout.spec.horizontalPadding,
        ),
      ],
    );
  }

  Widget _buildChapterTurnOutgoingBody(
    BuildContext context,
    ReaderThemePreset preset,
    ReaderChapterTurn turn,
  ) {
    final content = ReaderPageContent(
      page: turn.page,
      spec: turn.spec,
      imageProviderFactory: widget.imageProviderFactory,
    );
    if (!turn.bookmarked) return content;
    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        ReaderBookmarkRibbon(
          color:
              turn.bookmarkColor ??
              preset.paletteOf(context).selectionAccentColor,
          textInset: turn.spec.horizontalPadding,
        ),
      ],
    );
  }

  Widget _buildFullPageSheet(
    BuildContext context,
    ReaderThemePreset preset, {
    required Widget body,
    required ReaderPageChromeSnapshot chrome,
    required bool includeBackground,
  }) {
    final header = _buildReaderHeader(
      context,
      preset,
      chapterTitle: chrome.chapterTitle,
      chapterIndex: chrome.chapterIndex,
      chapterCount: chrome.chapterCount,
      pageIndex: chrome.pageIndex,
      pageCount: chrome.pageCount,
      progress: chrome.progress,
      interactive: false,
    );
    final playerReserved =
        _playerPillHostKey.currentState?.reservePlayerSlot ?? false;
    final playerPlaceholder = playerReserved
        ? SizedBox(height: ReaderPlayerPillHost.slotHeightFor(context))
        : null;
    final footer = _buildReaderFooter(
      context,
      preset,
      player: playerPlaceholder,
      chapterTitle: chrome.chapterTitle,
      chapterIndex: chrome.chapterIndex,
      chapterCount: chrome.chapterCount,
      pageIndex: chrome.pageIndex,
      pageCount: chrome.pageCount,
      progress: chrome.progress,
      includeKeys: false,
    );
    final effectiveFooter = _desktopImmersive
        ? null
        : footer ?? playerPlaceholder;
    final sheetContent = SafeArea(
      child: Column(
        children: [
          ?header,
          Expanded(child: body),
          ?effectiveFooter,
        ],
      ),
    );
    if (!includeBackground) return sheetContent;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(child: _buildReadingBackground(context)),
        sheetContent,
      ],
    );
  }

  Widget _wrapFullPageTurnSurface(Widget child) => ClipRect(
    key: const ValueKey('reader-full-page-turn-overlay'),
    child: ExcludeSemantics(
      child: ReaderIllustrationBookScope(
        bookId: widget.bookId,
        child: ImageFiltered(
          imageFilter: _readerWhitePointFilter(_preferences.negativeBrightness),
          enabled: _preferences.negativeBrightness > 0,
          child: child,
        ),
      ),
    ),
  );

  Widget _buildFullPageTurnOverlay(
    BuildContext context,
    ReaderThemePreset preset,
  ) {
    if (!_paged || _nativeEpub) return const SizedBox.shrink();
    final preserveBackdrop =
        _contentBackgroundColor.a < 1 ||
        _displayPreferences.effectiveBackgroundColor.a < 1;
    final paperColor = Color.alphaBlend(
      _effectiveBackgroundColor,
      preset.backgroundColor,
    );
    return ListenableBuilder(
      listenable: _fullPageTurnController,
      builder: (context, _) {
        final state = _fullPageTurnController.state;
        final pendingTurn = _chapterTurnRequest;
        if (state == null) {
          // While the next/previous chapter is still loading, Layer 1 holds
          // the outgoing body and chrome directly (preserving its negative-
          // brightness filter and single-instance text widgets). Only hold an
          // outgoing sheet on the single transition frame after loading ends
          // before ReaderPagedView attaches its chapter-turn animation.
          final holdAfterLoad =
              !_loading &&
              pendingTurn != null &&
              _preferences.pageTurnStyle != ReaderPageTurnStyle.none &&
              !_preferences.instantSwipeTurn &&
              !einkModeNotifier.value &&
              !_reduceReaderMotion;
          if (!holdAfterLoad) return const SizedBox.shrink();
          final chrome =
              pendingTurn.chrome ??
              ReaderPageChromeSnapshot(
                chapterTitle: _displayChapterTitle,
                chapterIndex: _index,
                chapterCount: _chapters.length,
                pageIndex: _pageIndex,
                pageCount: _readerPageCount,
                progress: _chapterProgress(),
              );
          return _wrapFullPageTurnSurface(
            _buildFullPageSheet(
              context,
              preset,
              body: _buildChapterTurnOutgoingBody(context, preset, pendingTurn),
              chrome: chrome,
              includeBackground: true,
            ),
          );
        }

        switch (state) {
          case ReaderFullPageCurlTurn():
            final outgoing = RepaintBoundary(
              child: _buildFullPageSheet(
                context,
                preset,
                body: _buildFullPageBody(
                  context,
                  preset,
                  state.layout,
                  state.fromIndex,
                ),
                chrome: _chromeSnapshotForPage(state.layout, state.fromIndex),
                includeBackground: true,
              ),
            );
            final incoming = RepaintBoundary(
              child: _buildFullPageSheet(
                context,
                preset,
                body: _buildFullPageBody(
                  context,
                  preset,
                  state.layout,
                  state.toIndex,
                ),
                chrome: _chromeSnapshotForPage(state.layout, state.toIndex),
                includeBackground: true,
              ),
            );
            if (state.style.usesPageShader) {
              return _wrapFullPageTurnSurface(
                ReaderPageRipple(
                  key: ObjectKey(state.turnKey),
                  style: state.style,
                  outgoing: outgoing,
                  incoming: incoming,
                  progress: state.animation,
                  forward: state.forward,
                  originY: state.originY,
                  backgroundColor: paperColor,
                  onReady: state.onShaderReady ?? () {},
                ),
              );
            }
            return _wrapFullPageTurnSurface(
              AnimatedBuilder(
                animation: state.animation,
                builder: (context, _) => ReaderPageCurl(
                  preserveBackdrop: preserveBackdrop,
                  outgoing: outgoing,
                  incoming: incoming,
                  progress: state.animation.value,
                  originY: state.originY,
                  forward: state.forward,
                  backgroundColor: paperColor,
                ),
              ),
            );

          case ReaderFullPageScrollTurn():
            final cover = state.style == ReaderPageTurnStyle.cover;
            final leftSheet = RepaintBoundary(
              child: _buildFullPageSheet(
                context,
                preset,
                body: _buildFullPageBody(
                  context,
                  preset,
                  state.layout,
                  state.leftIndex,
                ),
                chrome: _chromeSnapshotForPage(state.layout, state.leftIndex),
                includeBackground: cover,
              ),
            );
            final rightSheet = RepaintBoundary(
              child: _buildFullPageSheet(
                context,
                preset,
                body: _buildFullPageBody(
                  context,
                  preset,
                  state.layout,
                  state.rightIndex,
                ),
                chrome: _chromeSnapshotForPage(state.layout, state.rightIndex),
                includeBackground: cover,
              ),
            );
            final fixedBackground = cover
                ? null
                : RepaintBoundary(child: _buildReadingBackground(context));
            return _wrapFullPageTurnSurface(
              ValueListenableBuilder<double>(
                valueListenable: state.fraction,
                builder: (context, fraction, _) => ReaderHorizontalSheets(
                  left: leftSheet,
                  right: rightSheet,
                  fraction: fraction,
                  cover: cover,
                  background: fixedBackground,
                ),
              ),
            );

          case ReaderFullPageChapterTurn():
            final turn = state.turn;
            final outgoingChrome =
                turn.chrome ??
                ReaderPageChromeSnapshot(
                  chapterTitle: _displayChapterTitle,
                  chapterIndex: _index,
                  chapterCount: _chapters.length,
                  pageIndex: null,
                  pageCount: null,
                  progress: _chapterProgress(),
                );
            final incomingChrome = _chromeSnapshotForPage(
              state.layout,
              state.incomingIndex,
            );
            final slide = state.style == ReaderPageTurnStyle.slide;
            final outgoing = RepaintBoundary(
              child: _buildFullPageSheet(
                context,
                preset,
                body: _buildChapterTurnOutgoingBody(context, preset, turn),
                chrome: outgoingChrome,
                includeBackground: !slide,
              ),
            );
            final incoming = RepaintBoundary(
              child: _buildFullPageSheet(
                context,
                preset,
                body: _buildFullPageBody(
                  context,
                  preset,
                  state.layout,
                  state.incomingIndex,
                ),
                chrome: incomingChrome,
                includeBackground: !slide,
              ),
            );
            if (state.style.usesPageShader) {
              return _wrapFullPageTurnSurface(
                ReaderPageRipple(
                  key: ValueKey((
                    turn,
                    state.layout,
                    state.incomingIndex,
                    state.style,
                  )),
                  style: state.style,
                  outgoing: outgoing,
                  incoming: incoming,
                  progress: state.animation,
                  forward: state.forward,
                  originY: turn.rippleOriginY,
                  backgroundColor: paperColor,
                  onReady: state.onShaderReady ?? () {},
                ),
              );
            }
            if (state.style == ReaderPageTurnStyle.curl) {
              return _wrapFullPageTurnSurface(
                AnimatedBuilder(
                  animation: state.animation,
                  builder: (context, _) => ReaderPageCurl(
                    preserveBackdrop: preserveBackdrop,
                    outgoing: outgoing,
                    incoming: incoming,
                    progress: state.animation.value,
                    originY: turn.rippleOriginY,
                    forward: state.forward,
                    backgroundColor: paperColor,
                  ),
                ),
              );
            }
            final cover = state.style == ReaderPageTurnStyle.cover;
            final fixedBackground = slide
                ? RepaintBoundary(child: _buildReadingBackground(context))
                : null;
            return _wrapFullPageTurnSurface(
              AnimatedBuilder(
                animation: state.animation,
                builder: (context, _) => ReaderHorizontalSheets(
                  left: state.forward ? outgoing : incoming,
                  right: state.forward ? incoming : outgoing,
                  fraction: state.forward
                      ? state.animation.value
                      : 1 - state.animation.value,
                  cover: cover,
                  background: fixedBackground,
                ),
              ),
            );
        }
      },
    );
  }

  Widget _buildReaderSurface(BuildContext context) {
    final preset = _effectivePreset;
    final desktop = isMediaDesktop && !DesktopPlatform.isMiniWindow;
    // One decision per build, from the live scope, never from the animated
    // theme tokens. Archive keeps the Wenku8/glass chrome untouched.
    final classic = AppUiScope.isClassic(context);
    final windowPadding = MediaQuery.paddingOf(context);
    final overlayStyle = preset.isDark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    final loadingTurnChrome = _loading ? _chapterTurnRequest?.chrome : null;
    final surface = PopScope<Object?>(
      canPop: !_desktopImmersive && !_controlsVisible && !_autoRead.isActive,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _poppingRoute = true;
          _ideasSheetOpen = false;
          _readerPanelOpen = false;
          _syncDesktopShell();
          _syncSystemBars();
          return;
        }
        if (_desktopImmersive) {
          _exitDesktopImmersion();
        } else if (_controlsVisible) {
          _toggleControls();
        } else if (_autoRead.isActive) {
          _stopAutoTurn();
        }
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle.copyWith(
          statusBarColor: _effectiveBackgroundColor,
          systemNavigationBarColor: _effectiveBackgroundColor,
        ),
        child: Theme(
          data: preset.theme(Theme.of(context)),
          child: Scaffold(
            resizeToAvoidBottomInset: false,
            backgroundColor: _effectiveBackgroundColor,
            body: LayoutBuilder(
              builder: (context, constraints) {
                _readingBackgroundSize = constraints.biggest;
                return Stack(
                  key: _readingBackgroundKey,
                  fit: StackFit.expand,
                  children: [
                    Positioned.fill(
                      child: ImageFiltered(
                        imageFilter: _readerWhitePointFilter(
                          _preferences.negativeBrightness,
                        ),
                        enabled: _preferences.negativeBrightness > 0,
                        child: _buildReadingBackground(context),
                      ),
                    ),
                    SafeArea(
                      minimum: EdgeInsets.only(
                        bottom: desktop && _desktopDockFixed ? 48 : 0,
                      ),
                      child: Column(
                        children: [
                          ?_buildReaderHeader(
                            context,
                            preset,
                            chapterTitle: loadingTurnChrome?.chapterTitle,
                            chapterIndex: loadingTurnChrome?.chapterIndex,
                            chapterCount: loadingTurnChrome?.chapterCount,
                            pageIndex: loadingTurnChrome?.pageIndex,
                            pageCount: loadingTurnChrome?.pageCount,
                            progress: loadingTurnChrome?.progress,
                          ),
                          Expanded(
                            child: ReaderPlayerPillHost(
                              key: _playerPillHostKey,
                              bookId: widget.bookId,
                              deferPlayerResize: () =>
                                  (_pagedKey.currentState?.isTurning ??
                                      false) ||
                                  _chapterTurnRequest != null,
                              preset: preset,
                              animate: !einkModeNotifier.value,
                              controlsVisible:
                                  _controlsVisible || _desktopImmersive,
                              highlightOnScreen: () => readerNarrationOnScreen(
                                layout: _chapterLayout,
                                range: _narrationRange,
                                paged: _paged,
                                pageIndex: _pageIndex,
                                scrollController: _scrollController,
                                scrollOffset: _joined
                                    ? _joinedKey.currentState?.position?.scroll
                                    : null,
                              ),
                              normalPage: () => readerSyncPillNormalPage(
                                layout: _chapterLayout,
                                paged: _paged,
                                pageIndex: _pageIndex,
                              ),
                              onReturnOriginalProgress:
                                  _returnToOriginalProgress,
                              // 「从本页听」= 从当前页第一段重新起播，引擎跟圆钮
                              // 听书同一个默认值（系统朗读时留在阅读页念，不再
                              // 硬吃作品音频），由 `_openListening` 统一分派。
                              onListenFromPage: () =>
                                  unawaited(_openListening(fromPage: true)),
                              viewportChanges: _scrollController,
                              footerBuilder: _desktopImmersive
                                  ? (_) => const SizedBox.shrink()
                                  : readerHasConfiguredTips(_preferences.style)
                                  ? (player) => _buildReaderFooter(
                                      context,
                                      preset,
                                      player: player,
                                      chapterTitle:
                                          loadingTurnChrome?.chapterTitle,
                                      chapterIndex:
                                          loadingTurnChrome?.chapterIndex,
                                      chapterCount:
                                          loadingTurnChrome?.chapterCount,
                                      pageIndex: loadingTurnChrome?.pageIndex,
                                      pageCount: loadingTurnChrome?.pageCount,
                                      progress: loadingTurnChrome?.progress,
                                    )
                                  : _preferences.showReadingInfo
                                  ? (player) => ListenableBuilder(
                                      listenable: _scrollController,
                                      builder: (context, _) =>
                                          _buildReaderFooter(
                                            context,
                                            preset,
                                            player: player,
                                            chapterTitle:
                                                loadingTurnChrome?.chapterTitle,
                                            chapterIndex:
                                                loadingTurnChrome?.chapterIndex,
                                            chapterCount:
                                                loadingTurnChrome?.chapterCount,
                                            pageIndex: loadingTurnChrome != null
                                                ? loadingTurnChrome.pageIndex
                                                : _chapterLayout == null
                                                ? null
                                                : _pageIndex,
                                            pageCount: loadingTurnChrome != null
                                                ? loadingTurnChrome.pageCount
                                                : _readerPageCount,
                                            progress:
                                                loadingTurnChrome?.progress,
                                          )!,
                                    )
                                  : null,
                              child: SizedBox.expand(
                                key: _viewportKey,
                                child: ColoredBox(
                                  color: _contentBackgroundColor,
                                  child: AnimatedBuilder(
                                    animation: _scrollController,
                                    child: ReaderIllustrationBookScope(
                                      bookId: widget.bookId,
                                      child: _buildContent(
                                        preset,
                                        windowPadding,
                                      ),
                                    ),
                                    builder: (context, content) =>
                                        ReaderBookmarkPull(
                                          enabled:
                                              classic &&
                                              !_loading &&
                                              _error == null &&
                                              _progressReady &&
                                              _selection == null &&
                                              !_controlsVisible,
                                          paged: _paged,
                                          preset: preset,
                                          backgroundColor:
                                              _displayPreferences
                                                      .useCustomImage ||
                                                  _contentBackgroundColor.a == 0
                                              ? _contentBackgroundColor
                                              : null,
                                          showSavedRibbon: !_paged,
                                          ribbonTextInset:
                                              _chapterLayout
                                                  ?.spec
                                                  .horizontalPadding ??
                                              _preferences.horizontalPadding,
                                          locationKey: (
                                            widget.bookId,
                                            _chapter.itemId,
                                            _paged ? _pageIndex : _textOffset,
                                          ),
                                          isBookmarked:
                                              classic && _currentPageBookmarked,
                                          onAdd: _addCurrentBookmark,
                                          onRemove: _removeVisiblePageBookmarks,
                                          child: content!,
                                        ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Positioned.fill(
                      child: IgnorePointer(
                        child: _buildFullPageTurnOverlay(context, preset),
                      ),
                    ),
                    if (!desktop &&
                        !classic &&
                        !_settingsPreviewActive &&
                        !_progressPreviewActive)
                      ReaderEdgeBlur(animation: _chrome)
                    // The empty slot keeps the chrome elements in place across a
                    // style switch, so the pager/menu subtree is never recreated.
                    else
                      const SizedBox.shrink(),
                    if (!desktop)
                      _menuEdge(
                        top: true,
                        child: _buildToolbar(preset, classic: classic),
                      ),
                    if (_searchHighlight != null || _bookFindSession != null)
                      Positioned(
                        top: windowPadding.top + (desktop ? 8 : 58),
                        left: 12,
                        right: 12,
                        child: SafeArea(
                          bottom: false,
                          child: ReaderSearchSessionBar(
                            query:
                                _chapterFindSession?.query ??
                                _bookFindSession?.query ??
                                '',
                            index:
                                _chapterFindSession?.selectedIndex ??
                                _bookFindSession?.selectedIndex ??
                                0,
                            count:
                                _chapterFindSession?.matches.length ??
                                _bookFindSession?.hits.length ??
                                0,
                            onPrevious: () => unawaited(_moveSearchResult(-1)),
                            onNext: () => unawaited(_moveSearchResult(1)),
                            onResults: () => unawaited(_reopenSearchResults()),
                            onClose: _closeSearchSession,
                          ),
                        ),
                      ),
                    Positioned.fill(
                      child: Column(
                        children: [
                          // The rail shares the safe height left above all
                          // bottom player rows and controls. It hides when no
                          // complete 48dp target fits in a short viewport.
                          Expanded(
                            child:
                                _controlsVisible &&
                                    !_desktopImmersive &&
                                    !_settingsPreviewActive &&
                                    !_progressPreviewActive &&
                                    _menuSettings.floatingRailVisible
                                ? Padding(
                                    padding: EdgeInsets.fromLTRB(
                                      windowPadding.left + 8,
                                      windowPadding.top + 76,
                                      windowPadding.right + 8,
                                      8,
                                    ),
                                    child: Align(
                                      alignment: Alignment.topCenter,
                                      child: ReaderFloatingRail(
                                        settings: _menuSettings,
                                        style: _preferences.style,
                                        preset: preset,
                                        brightness: _preferences.brightness,
                                        followSystemBrightness:
                                            _preferences.followSystemBrightness,
                                        autoReadActive: _autoRead.isActive,
                                        pageAnim: readerFloatingPageAnimIndex(
                                          _preferences,
                                        ),
                                        chineseMode: ReaderContentConfig.global
                                            .integer('chineseConverterType'),
                                        onAction: (action) => unawaited(
                                          _readerFloatingAction(action),
                                        ),
                                        onBrightnessChanged: _changeBrightness,
                                        onFollowSystemBrightness:
                                            _followSystemBrightness,
                                        onThemeSelected: _selectReaderTheme,
                                        onPageAnimSelected:
                                            _selectReaderAnimation,
                                        onChineseModeSelected: (mode) => unawaited(
                                          ReaderContentConfig.saveGlobal({
                                            'chineseConverterType': mode,
                                          }).then(
                                            (_) =>
                                                _reloadReaderContentSettings(),
                                          ),
                                        ),
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                          if (_desktopImmersive)
                            const SizedBox.shrink()
                          else if (desktop) ...[
                            if (_controlsVisible &&
                                !_settingsPreviewActive &&
                                !_progressPreviewActive)
                              _buildReaderMenuPlayers(preset, desktop: true),
                            _desktopDock(preset),
                          ] else
                            AnimatedBuilder(
                              animation: _chrome,
                              child: _buildReaderControls(
                                preset,
                                classic: classic,
                              ),
                              builder: (context, child) => Offstage(
                                offstage:
                                    _chrome.value == 0 ||
                                    _settingsPreviewActive,
                                child: child,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (classic && !desktop)
                      Positioned.fill(
                        child: AnimatedBuilder(
                          animation: _chrome,
                          builder: (context, _) => Offstage(
                            offstage:
                                _settingsPreviewActive ||
                                _progressPreviewActive,
                            child: _buildClassicFloatingCapsule(
                              preset,
                              _chrome.value,
                            ),
                          ),
                        ),
                      ),
                    if (classic)
                      ReaderToast(
                        message: _readerToastMessage,
                        immediateDismiss: _readerToastImmediateDismiss,
                        reduceMotion: preset.isEink || _reduceReaderMotion,
                      ),
                    // 墨水屏软件白闪：盖全屏白帧，迫使 EPD 控制器全量刷新。
                    if (_einkFlashVisible)
                      const Positioned.fill(
                        child: ColoredBox(color: Colors.white),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    // Keep ancestry stable when paper changes while a panel is open: only the
    // performance policy changes, not the pager/scroll controller identity.
    return PerformanceScope(
      preferences: preset.isEink
          ? const PerformancePreferences(enabled: true)
          : PerformanceScope.of(context),
      explicitReduceMotion: preset.isEink || _reduceReaderMotion,
      child: surface,
    );
  }

  Widget _menuEdge({required bool top, required Widget child}) => Positioned(
    top: top ? 0 : null,
    bottom: top ? null : 0,
    left: 0,
    right: 0,
    child: ReaderChromeLayer(
      animation: _settingsPreviewActive || _progressPreviewActive
          ? const AlwaysStoppedAnimation(0)
          : _chrome,
      interactionThreshold: 0,
      slide: Offset(0, top ? -1 : 1),
      child: child,
    ),
  );

  /// Wenku8's transparent header rides above the progressive edge; fqapp-only
  /// actions move to a real overflow menu instead of squeezing the book title.
  /// The classic style gets its own solid, two-line header.
  Widget _buildToolbar(ReaderThemePreset preset, {required bool classic}) =>
      classic
      ? _buildClassicToolbar(preset)
      : Material(
          key: const ValueKey('reader-toolbar'),
          color: preset.isEink || MediaQuery.highContrastOf(context)
              ? preset.paletteOf(context).panelColor
              : Colors.transparent,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
              child: Row(
                children: [
                  SizedBox(
                    width: 88,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: GlassIconButton(
                        key: const ValueKey('reader-back-entry'),
                        icon: CupertinoIcons.back,
                        label: '返回书籍',
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      widget.title,
                      key: const ValueKey('reader-header-book-title'),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: preset.paletteOf(context).textColor,
                        fontSize: 16,
                        height: 1.25,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: GlassIconButton(
                      key: const ValueKey('reader-header-listen'),
                      icon: CupertinoIcons.headphones,
                      label: _supportsReaderListening
                          ? '听书'
                          : windowsSystemTtsUnavailableMessage,
                      onPressed:
                          !_supportsReaderListening ||
                              _loading ||
                              _error != null
                          ? null
                          : () => unawaited(_openListening(fromPage: true)),
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: GlassMenuAnchor(
                      child: Builder(
                        builder: (anchor) => GlassIconButton(
                          key: const ValueKey('reader-header-more'),
                          icon: CupertinoIcons.ellipsis,
                          label: '更多阅读操作',
                          onPressed: () => unawaited(
                            _showReaderActions(anchor, includeBookmarks: true),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

  Widget _buildClassicToolbar(ReaderThemePreset preset) {
    // The shelf icon must follow shelf writes without rebuilding the page.
    return ValueListenableBuilder<int>(
      valueListenable: ShelfStore.instance.listenable,
      builder: (context, _, _) => ReaderClassicToolbar(
        preset: preset,
        showCache: !widget.localOnly && !_readerBookIsImported,
        showComments:
            !_readerBookIsImported &&
            !_loading &&
            _error == null &&
            _paragraphCommentsAvailable,
        commentsEnabled: _paragraphCommentsEnabled,
        inShelf: inShelf(_shelfEntry),
        onBack: () => Navigator.of(context).pop(),
        onCache: () => unawaited(_showCache()),
        onToggleComments: _toggleParagraphComments,
        onShelf: () => unawaited(
          toggleShelf(context, _shelfEntry, onMessage: _showMessage),
        ),
        onShare: widget.localOnly || _readerBookIsImported
            ? null
            : () => unawaited(_shareBook()),
        onMore: () => unawaited(_showClassicMore()),
      ),
    );
  }

  /// [keyPrefix] keeps the classic overflow menu's keys distinct from the
  /// toolbar's direct entries, which stay visible while the menu is open.
  /// [includeBookmarks] exposes 书签 in the toolbar overflow.
  /// [includeDisplayEntries] keeps
  /// 阅读设置/专注阅读·隐藏控件 in the menu for the archive toolbar; the
  /// classic chrome already exposes both (底板 设置 / 点正文中央).
  /// [compactWidth] shrinks the card to its labels for the classic reader.
  Future<void> _showReaderActions(
    BuildContext anchor, {
    String keyPrefix = '',
    bool preferBelow = false,
    bool compactWidth = false,
    bool includeBookmarks = false,
    bool includeDisplayEntries = true,
  }) async {
    _readerPanelOpen = true;
    final String? action;
    try {
      action = await showGlassMenu<String>(
        context: anchor,
        reduceMotion: _reduceReaderMotion,
        preferBelow: preferBelow,
        compactWidth: compactWidth,
        useRawSystemInsets: true,
        builder: (menu) {
          final column = Column(
            mainAxisSize: MainAxisSize.min,
            // Compact classic menus hug their widest label; stretching every row
            // to that width keeps the icons/labels on one left edge.
            crossAxisAlignment: compactWidth
                ? CrossAxisAlignment.stretch
                : CrossAxisAlignment.center,
            children: [
              if (!widget.localOnly && !_readerBookIsImported)
                GlassMenuItem(
                  key: ValueKey('${keyPrefix}reader-cache'),
                  icon: CupertinoIcons.tray_arrow_down,
                  label: '缓存',
                  onPressed: () => Navigator.pop(menu, 'cache'),
                ),
              if (_canRefreshCurrentOnlineChapter)
                GlassMenuItem(
                  key: ValueKey('${keyPrefix}reader-refresh-chapter'),
                  icon: LucideIcons.refresh_cw,
                  label: _refreshingCurrentChapter ? '正在刷新本章…' : '刷新本章',
                  enabled: !_refreshingCurrentChapter,
                  order: 1,
                  onPressed: () => Navigator.pop(menu, 'refresh-chapter'),
                ),
              if (!_loading &&
                  _error == null &&
                  _ideas.total > 0 &&
                  _chapterEndParagraph() != null)
                GlassMenuItem(
                  key: ValueKey('${keyPrefix}reader-toolbar-chapter-comments'),
                  icon: CupertinoIcons.chat_bubble,
                  label: '本章评论',
                  order: 2,
                  onPressed: () => Navigator.pop(menu, 'comments'),
                ),
              GlassMenuItem(
                key: ValueKey('${keyPrefix}reader-shelf-button'),
                icon: inShelf(_shelfEntry)
                    ? CupertinoIcons.bookmark_fill
                    : CupertinoIcons.bookmark,
                label: inShelf(_shelfEntry) ? '已在书架' : '加入书架',
                order: 3,
                onPressed: () => Navigator.pop(menu, 'shelf'),
              ),
              // The default eight tools leave bookmark management in overflow.
              if (includeBookmarks)
                GlassMenuItem(
                  key: ValueKey('${keyPrefix}reader-bookmarks-entry'),
                  icon: CupertinoIcons.bookmark,
                  label: '书签',
                  order: 4,
                  onPressed: () => Navigator.pop(menu, 'bookmarks'),
                ),
              if (includeDisplayEntries && !_loading && _progressReady)
                GlassMenuItem(
                  key: ValueKey('${keyPrefix}reader-find-entry'),
                  icon: CupertinoIcons.search,
                  label: '本章查找',
                  order: 5,
                  onPressed: () => Navigator.pop(menu, 'find'),
                ),
              // 经典主题的菜单只保留动作项；阅读设置与隐藏控件分别由底板“设置”
              // 和点击正文中央承担，菜单里不再重复。
              if (includeDisplayEntries)
                GlassMenuItem(
                  key: ValueKey('${keyPrefix}reader-more-settings'),
                  icon: CupertinoIcons.textformat,
                  label: '阅读设置',
                  order: 5,
                  onPressed: () => Navigator.pop(menu, 'settings'),
                ),
              if (includeDisplayEntries)
                GlassMenuItem(
                  key: ValueKey('${keyPrefix}reader-more-hide'),
                  icon: CupertinoIcons.chevron_up,
                  label: '专注阅读 · 隐藏控件',
                  order: 6,
                  onPressed: () => Navigator.pop(menu, 'hide'),
                ),
            ],
          );
          // IntrinsicWidth resolves the widest row, then stretch fills exactly
          // that width; without it stretch would take the whole 248dp cap.
          return compactWidth ? IntrinsicWidth(child: column) : column;
        },
      );
    } finally {
      _releaseReaderPanelIfCurrent();
    }
    if (!mounted) return;
    switch (action) {
      case 'cache':
        await _showCache();
      case 'comments':
        await _showIdeas(focusParaIndex: _chapterEndParagraph());
      case 'refresh-chapter':
        await _refreshCurrentOnlineChapter();
      case 'shelf':
        await toggleShelf(context, _shelfEntry);
      case 'bookmarks':
        await _showBookmarks();
      case 'find':
        await _showFind();
      case 'settings':
        await _showAppearanceSettings();
      case 'hide':
        _setControlsVisible(false);
    }
  }

  Widget _buildReaderControls(
    ReaderThemePreset preset, {
    required bool classic,
  }) => Column(
    key: _bottomControlsKey,
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Visibility(
        visible: !_settingsPreviewActive && !_progressPreviewActive,
        maintainSize: true,
        maintainState: true,
        maintainAnimation: true,
        child: ReaderChromeLayer(
          animation: _chrome,
          interactionThreshold: 0,
          maintainSize: true,
          slide: const Offset(0, 1),
          clip: false,
          child: _buildReaderMenuPlayers(preset, classic: classic),
        ),
      ),
      Builder(
        builder: (context) => classic
            // The archive dock runs its own chrome layers; the classic sheet is
            // one Material panel, so the same `_chrome` drives it from outside.
            // `maintainSize` keeps the measured height (and the selection bar's
            // clearance) identical while it slides, and reduce-motion/e-ink
            // already jump `_chrome` straight to its end value.
            ? ReaderChromeLayer(
                key: _classicControlsKey,
                animation: _chrome,
                interactionThreshold: 0,
                maintainSize: true,
                slide: const Offset(0, 1),
                clip: false,
                child: ReaderEngineSwitch(
                  bookId: widget.bookId,
                  onSwitch: () =>
                      _openListening(fromPage: true, keepControls: true),
                  child: ReaderAudioBridge.buildClassicMenu(
                    context,
                    bookId: widget.bookId,
                    builder: (hasPlayback, onToggle) => ReaderClassicControls(
                      key: const ValueKey('reader-classic-controls'),
                      menuSettings: _menuSettings,
                      onToolSelected: (tool) =>
                          unawaited(_selectReaderTool(tool)),
                      progressControl:
                          _menuSettings.text('progressBarBehavior', 'page') ==
                              'page'
                          ? _readerPageProgressControl(preset)
                          : null,
                      preset: preset,
                      chapterIndex: _index,
                      chapterCount: _chapters.length,
                      chapterTitleAt: (index) =>
                          _chapters[index.clamp(0, _chapters.length - 1)].title,
                      onPrevious: _index > 0 && !_loading ? _prev : null,
                      onNext: _index < _chapters.length - 1 && !_loading
                          ? _next
                          : null,
                      onSeekEnd: (index) => unawaited(_jumpToChapter(index)),
                      onDirectory: _showDirectory,
                      onAppearance: _showAppearanceSettings,
                      onSettings: () =>
                          _selectReaderTool(ReaderBottomTool.more),
                      onSearch: _loading || !_progressReady
                          ? null
                          : _showFullSearch,
                      onAutoTurn: _toggleAutoTurn,
                      autoTurnActive: _autoRead.isActive,
                      onReplace: _showTextReplacement,
                      hasPlayback: hasPlayback,
                      onListen:
                          !_supportsReaderListening ||
                              _loading ||
                              _error != null ||
                              _openingListening
                          ? null
                          : () {
                              if (!hasPlayback) {
                                unawaited(_openListening(fromPage: true));
                              } else {
                                onToggle?.call();
                              }
                            },
                      onAi: _showAiPanel,
                      aiLabel: _currentAiView?.hasCache == true
                          ? 'AI 已校对'
                          : 'AI 校对',
                    ),
                  ),
                ),
              )
            : ReaderControls(
                key: const ValueKey('reader-controls'),
                preferences: _displayPreferences,
                chapterIndex: _index,
                chapterTitle: _displayChapterTitle,
                fraction: _chapterLocalFraction,
                fractionListenable: _scrollController,
                fractionOf: () => _chapterLocalFraction,
                fractionEnabled: _controlsVisibility,
                animation: _settingsPreviewActive
                    ? const AlwaysStoppedAnimation(0)
                    : _chrome,
                previewing: _progressPreviewActive,
                onPrevious: _index > 0 && !_loading ? _prev : null,
                onNext: _index < _chapters.length - 1 && !_loading
                    ? _next
                    : null,
                onPreview: _previewChapterFraction,
                onCommitted: _commitChapterFraction,
                onPreviewChanged: _setChapterPreview,
                onDirectory: _showDirectory,
                onBookmarks: _showBookmarks,
                onNight: _toggleNightTheme,
                onAppearance: () => _showAppearanceSettings(
                  section: ReaderSettingsSection.appearance,
                ),
                onOperations: () => _showAppearanceSettings(
                  section: ReaderSettingsSection.operations,
                ),
                onFind: _loading || !_progressReady ? null : _showFind,
                onSearch: _loading || !_progressReady ? null : _showFullSearch,
                onAutoTurn: _toggleAutoTurn,
                autoTurnActive: _autoRead.isActive,
                onReplace: _showTextReplacement,
                onListen:
                    !_supportsReaderListening ||
                        _loading ||
                        _error != null ||
                        _openingListening
                    ? null
                    : () => unawaited(
                        _openListening(fromPage: true, keepControls: true),
                      ),
                onSettings: () =>
                    unawaited(_selectReaderTool(ReaderBottomTool.more)),
                menuSettings: _menuSettings,
                onToolSelected: (tool) => unawaited(_selectReaderTool(tool)),
                onAi: _showAiPanel,
                aiLabel: _currentAiView?.hasCache == true ? 'AI 已校对' : 'AI 校对',
              ),
      ),
    ],
  );

  Widget _errorView({Color? textColor}) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_chapters.isNotEmpty) ...[
            Text(
              _chapter.title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: textColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
          ],
          Text(
            _error ?? '正文加载失败',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: textColor ?? Theme.of(context).colorScheme.error,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: () => _load(startAtEnd: _requestedStartAtEnd),
            child: const Text('重试'),
          ),
          // 空版权页和暂不可用章节不应把整本书困在重试页。
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            children: [
              if (_index > 0)
                TextButton(onPressed: _prev, child: const Text('上一章')),
              TextButton(onPressed: _showDirectory, child: const Text('目录')),
              if (_index < _chapters.length - 1)
                TextButton(onPressed: _next, child: const Text('下一章')),
            ],
          ),
        ],
      ),
    ),
  );
}

class _ReaderBackgroundCrop extends FlowDelegate {
  final Size backgroundSize;
  final GlobalKey backgroundKey;
  final GlobalKey viewportKey;

  const _ReaderBackgroundCrop({
    required this.backgroundSize,
    required this.backgroundKey,
    required this.viewportKey,
  });

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tight(backgroundSize);

  @override
  void paintChildren(FlowPaintingContext context) {
    final background = backgroundKey.currentContext?.findRenderObject();
    final viewport = viewportKey.currentContext?.findRenderObject();
    if (background is! RenderBox ||
        viewport is! RenderBox ||
        !background.hasSize ||
        !viewport.hasSize) {
      return;
    }
    // Locate the fixed reading viewport, so the preview's own translation
    // does not cancel its movement or change the full-screen image crop.
    final origin = viewport.localToGlobal(Offset.zero, ancestor: background);
    context.paintChild(
      0,
      transform: Matrix4.translationValues(-origin.dx, -origin.dy, 0),
    );
  }

  @override
  bool shouldRelayout(_ReaderBackgroundCrop oldDelegate) =>
      oldDelegate.backgroundSize != backgroundSize;

  @override
  bool shouldRepaint(_ReaderBackgroundCrop oldDelegate) => true;
}

double? _readerWhitePointFilterInput;
ImageFilter? _readerWhitePointFilterOutput;

ImageFilter _readerWhitePointFilter(double negativeBrightness) {
  final clamped = negativeBrightness
      .clamp(
        ReaderPreferences.minNegativeBrightness,
        ReaderPreferences.maxNegativeBrightness,
      )
      .toDouble();
  if (_readerWhitePointFilterOutput case final cached?
      when _readerWhitePointFilterInput == clamped) {
    return cached;
  }
  final whitePoint = 1 - clamped;
  final linearScale = ColorFilter.matrix(<double>[
    whitePoint,
    0,
    0,
    0,
    0,
    0,
    whitePoint,
    0,
    0,
    0,
    0,
    0,
    whitePoint,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ]);
  // Scale in linear light: black stays black while the selected paper/highlight
  // colors lose emitted intensity without a translucent veil over the controls.
  final filter = ImageFilter.compose(
    outer: const ColorFilter.linearToSrgbGamma(),
    inner: ImageFilter.compose(
      outer: linearScale,
      inner: const ColorFilter.srgbToLinearGamma(),
    ),
  );
  _readerWhitePointFilterInput = clamped;
  _readerWhitePointFilterOutput = filter;
  return filter;
}

class _ReaderMiniWindowBar extends StatelessWidget {
  const _ReaderMiniWindowBar({
    required this.title,
    required this.barBackground,
    required this.border,
    required this.hoverBackground,
    required this.ink,
    required this.muted,
    required this.accent,
    required this.eink,
    required this.onRestore,
  });

  final String title;
  final Color barBackground;
  final Color border;
  final Color hoverBackground;
  final Color ink;
  final Color muted;
  final Color accent;
  final bool eink;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Material(
        color: barBackground,
        child: Container(
          key: const Key('reader-mini-window-bar'),
          height: 32,
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onPanStart: (_) =>
                      unawaited(DesktopPlatform.instance.startWindowDragging()),
                  onDoubleTap: onRestore,
                  child: SizedBox(
                    height: 32,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 10, right: 6),
                        child: Text(
                          title.trim().isNotEmpty ? title : '番茄OH',
                          key: const Key('reader-mini-window-title'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: muted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: DesktopPlatform.alwaysOnTop,
                builder: (context, pinned, _) => _ReaderMiniBarButton(
                  key: const Key('reader-mini-pin'),
                  tooltip: pinned ? '取消置顶' : '窗口置顶',
                  icon: pinned ? LucideIcons.pin : LucideIcons.pin_off,
                  color: pinned ? accent : muted,
                  hoverBackground: hoverBackground,
                  eink: eink,
                  onTap: () =>
                      unawaited(DesktopPlatform.instance.toggleAlwaysOnTop()),
                ),
              ),
              _ReaderMiniBarButton(
                key: const Key('reader-mini-restore'),
                tooltip: '还原窗口 (Esc)',
                icon: LucideIcons.maximize_2,
                color: muted,
                hoverBackground: hoverBackground,
                eink: eink,
                onTap: onRestore,
              ),
              _ReaderMiniBarButton(
                key: const Key('reader-mini-minimize'),
                tooltip: '最小化',
                icon: LucideIcons.minus,
                color: muted,
                hoverBackground: hoverBackground,
                eink: eink,
                onTap: () =>
                    unawaited(DesktopPlatform.instance.minimizeWindow()),
              ),
              _ReaderMiniBarButton(
                key: const Key('reader-mini-close'),
                tooltip: '关闭',
                icon: LucideIcons.x,
                color: muted,
                hoverBackground: eink ? Colors.black : const Color(0xFFC42B1C),
                hoverForeground: Colors.white,
                eink: eink,
                onTap: () => unawaited(DesktopPlatform.instance.closeWindow()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReaderMiniBarButton extends StatefulWidget {
  const _ReaderMiniBarButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.hoverBackground,
    this.hoverForeground,
    required this.eink,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final Color hoverBackground;
  final Color? hoverForeground;
  final bool eink;
  final VoidCallback onTap;

  @override
  State<_ReaderMiniBarButton> createState() => _ReaderMiniBarButtonState();
}

class _ReaderMiniBarButtonState extends State<_ReaderMiniBarButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        button: true,
        label: widget.tooltip,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: widget.eink
                  ? Duration.zero
                  : const Duration(milliseconds: 90),
              width: 28,
              height: 31,
              color: _hovered ? widget.hoverBackground : Colors.transparent,
              alignment: Alignment.center,
              child: Icon(
                widget.icon,
                size: 13.5,
                color: _hovered
                    ? (widget.hoverForeground ?? widget.color)
                    : widget.color,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
