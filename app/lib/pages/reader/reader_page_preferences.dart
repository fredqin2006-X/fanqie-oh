part of '../reader_page.dart';

/// Reader preferences, device/brightness control and the settings sheets.
extension _ReaderPagePreferences on _ReaderPageState {
  ReaderPageMode get _effectivePageMode => _autoRead.isActive
      ? (_preferences.autoReadPageMode == ReaderAutoReadPageMode.cover
            ? ReaderPageMode.paged
            : ReaderPageMode.scroll)
      : _preferences.pageMode;

  bool get _paged => _effectivePageMode == ReaderPageMode.paged;

  bool get _ownsDesktopShell =>
      isWindowsDesktop &&
      mounted &&
      !_poppingRoute &&
      !_leavingForChildRoute &&
      _chapters.isNotEmpty &&
      (_routeCurrent || _ideasSheetOpen || _readerPanelOpen);

  void _setDesktopSidebarOpen(bool open) {
    if (_preferences.desktopSidebarOpen == open) return;
    _preferencesDirty = true;
    _setState(() {
      _preferences = _preferences.copyWith(desktopSidebarOpen: open);
    });
    _syncDesktopShell();
    if (_preferencesReady) {
      unawaited(_savePreferences());
    }
  }

  void _toggleDesktopSidebar() =>
      _setDesktopSidebarOpen(!_preferences.desktopSidebarOpen);

  /// 阅读器自己的书架条目（issue #103）：详情页传了原 item 就用它，否则按本页
  /// 已有的书籍字段兜底。书架 key 是 `kind:id`，这里固定 'book'——漫画走自己的
  /// 阅读器（kind 'manga'），两者在书架上本就是两条。
  MediaItem get _shelfEntry =>
      widget.shelfItem ??
      MediaItem(
        id: shuqiBookIdFromReaderId(widget.bookId) ?? widget.bookId,
        source: shuqiBookIdFromReaderId(widget.bookId) != null
            ? shuqiSourceId
            : 'fanqie',
        title: widget.title,
        cover: widget.cover,
        author: '',
        badge: '',
        ep: '',
        kind: 'book',
      );

  /// 全局墨水屏模式覆盖阅读器显示预设（#15/#9）：开启时阅读器强制纯黑白，
  /// 不改用户保存的预设，关闭后恢复原预设。夜间切换等仍写保存的预设。
  ///
  /// 全局 OLED 纯黑同理：只在深色外观下生效，所以阅读背景强制到夜间预设
  ///（颜色再由 [ReaderThemeColors.isOled] 降到 #000000），退出深色后回到
  /// 原预设。
  ReaderThemePreset get _effectivePreset {
    if (einkModeNotifier.value) return ReaderThemePreset.eink;
    if (ThemeColors.of(context) != null) {
      return Theme.of(context).brightness == Brightness.dark
          ? ReaderThemePreset.dark
          : ReaderThemePreset.light;
    }
    if (oledActive()) return ReaderThemePreset.dark;
    return _preferences.themePreset;
  }

  Color get _effectiveBackgroundColor => einkModeNotifier.value
      ? Colors.white
      : ThemeColors.of(context)?.background ??
            _displayPreferences.effectiveBackgroundColor;

  /// The full reader background owns the image; foreground surfaces must let
  /// it show through. Keep the opaque palette color for chrome and page backs.
  Color get _contentBackgroundColor {
    final theme = Theme.of(context);
    final image = theme
        .extension<ThemePresentation>()
        ?.background(theme.brightness)
        .path;
    return !_effectivePreset.isEink &&
            ThemeColors.of(context) != null &&
            image != null
        ? Colors.transparent
        : _effectiveBackgroundColor;
  }

  /// 排版用的偏好：墨水屏模式下把预设换成 eink，正文/标题才是 #000000。
  ///
  /// 页面背景早就走 [_effectivePreset]，但 [ReaderLayoutSpec] 的正文、标题
  /// 颜色和 [ReaderControls] 自己的读色都取自这里传入的 preferences。之前
  /// 两处直接传 [_preferences]，于是全局墨水屏开启后正文仍用用户保存预设的
  /// textColor（默认米白 #292724）——实测设备上正文主色 RGB(41,39,36)，
  /// 墨水屏把它量化成明显发灰的一档。保存的预设不动，关闭墨水屏即恢复。
  ReaderPreferences get _displayPreferences {
    if (einkModeNotifier.value) {
      return _preferences.copyWith(
        themePreset: ReaderThemePreset.eink,
        useCustomImage: false,
        // 墨水屏最低 500 字重：Flutter 没有关亚像素抗锯齿的 API，
        // 加粗是唯一能用的笔画加深手段。
        fontWeight: einkEffectiveFontWeight(
          eink: true,
          fontWeight: _preferences.fontWeight,
        ),
      );
    }
    // OLED：正文 / 标题颜色同样要走夜间，否则排版层会继续用保存预设的浅色
    // 纸面正文色，在纯黑底上既刺眼又和背景对不上。
    final colors = ThemeColors.of(context);
    if (colors == null && oledActive()) {
      return _preferences.copyWith(
        themePreset: ReaderThemePreset.dark,
        useCustomImage: false,
      );
    }
    if (colors == null) return _preferences;
    // A global custom theme owns the reader's five phase-one color tokens too.
    // Keep the saved reader paper untouched, so leaving the custom theme
    // restores the user's reader preset and any later reader-only settings.
    final values = <String, Object?>{
      'bgType': 0,
      'bgStr': colors.background.toARGB32(),
      'bgTypeNight': 0,
      'bgStrNight': colors.background.toARGB32(),
      if (_preferences.explicitTextColorFor('') == null)
        'textColor': colors.text.toARGB32(),
      if (_preferences.explicitTextColorFor('Night') == null)
        'textColorNight': colors.text.toARGB32(),
      'textAccentColor': colors.accent.toARGB32(),
      'textAccentColorNight': colors.accent.toARGB32(),
      if (_preferences.explicitTextColorFor('') == null)
        'titleColor': colors.text.toARGB32(),
      if (_preferences.explicitTextColorFor('Night') == null)
        'titleColorNight': colors.text.toARGB32(),
    };
    return _preferences.copyWith(
      themePreset: _effectivePreset,
      style: _preferences.style.update(values),
      customBackgroundColor: colors.background.toARGB32(),
      useCustomImage: false,
    );
  }

  /// 原生层（MainActivity.dispatchKeyEvent）拦截到音量键或自定义翻页键后回调：
  /// 仅在阅读页当前路由、未显示控制栏、已开启音量键或自定义键码翻页时触发；
  /// 分页模式与滚动模式均支持。
  void _onVolumeKey(int direction) {
    if (!mounted ||
        !_routeCurrent ||
        _controlsVisible ||
        !(_preferences.volumeKeyTurn ||
            _menuSettings.strings('prevKeyCodes').isNotEmpty ||
            _menuSettings.strings('nextKeyCodes').isNotEmpty)) {
      return;
    }
    _closeSelectionBar(clearSelection: true);
    _clearLocationHighlight();
    _takeOverListening();
    _pauseAutoTurn();
    unawaited(_turnPage(direction, fromKey: true));
  }

  /// 根据当前状态同步原生是否拦截音量键：当阅读页是当前路由、未显示控制栏、
  /// 且开启音量键或自定义键码翻页时启用（分页与滚动模式均生效）。
  /// 其余情况放行系统音量。
  void _syncVolumeKeyEnabled() {
    unawaited(
      VolumeKeyService.instance.setEnabled(
        _routeCurrent &&
            (_preferences.volumeKeyTurn ||
                _menuSettings.strings('prevKeyCodes').isNotEmpty ||
                _menuSettings.strings('nextKeyCodes').isNotEmpty) &&
            !_controlsVisible,
        volumeKeys: _preferences.volumeKeyTurn,
        longPress: _menuSettings.flag('keyPageOnLongPress'),
        previousKeys: _menuSettings
            .strings('prevKeyCodes')
            .map(int.tryParse)
            .whereType<int>()
            .toList(),
        nextKeys: _menuSettings
            .strings('nextKeyCodes')
            .map(int.tryParse)
            .whereType<int>()
            .toList(),
      ),
    );
  }

  void _releaseReaderPanelIfCurrent() {
    if (!mounted || !_readerPanelOpen) return;
    if (_routeCurrent) {
      _readerPanelOpen = false;
      _syncDesktopShell();
      _syncSystemBars();
    }
  }

  void _releaseSystemBarsForChildRoute() {
    _readerPanelOpen = false;
    _leavingForChildRoute = true;
    _syncDesktopShell();
    _syncSystemBars();
  }

  void _finishChildRouteNavigation() {
    if (!mounted || !_leavingForChildRoute) return;
    if (_routeCurrent) {
      _leavingForChildRoute = false;
      _syncDesktopShell();
      _syncSystemBars();
    }
  }

  void _syncSystemBars({bool force = false}) {
    if (!_preferencesReady) return;
    final request = (
      enabled:
          !_poppingRoute &&
          !_leavingForChildRoute &&
          _deviceActive &&
          (_routeCurrent || _ideasSheetOpen || _readerPanelOpen) &&
          _chapters.isNotEmpty,
      showStatusBar:
          _preferences.showSystemStatusBar &&
          !(readerHasConfiguredTips(_preferences.style) &&
              _preferences.style.integer('headerMode', 2) == 1),
      showNavigationBar: _preferences.showSystemNavigationBar,
    );
    if (!force && request == _lastSystemBarsRequest) return;
    _lastSystemBarsRequest = request;
    debugPrint(
      '[reader-system-bars] apply enabled=${request.enabled} '
      'status=${request.showStatusBar} navigation=${request.showNavigationBar} '
      'afterBackground=$force',
    );
    unawaited(
      _device.setImmersive(
        request.enabled,
        showStatusBar: request.showStatusBar,
        showNavigationBar: request.showNavigationBar,
      ),
    );
  }

  Future<void> _loadPreferences() async {
    ReaderPreferences preferences;
    try {
      preferences = await _loadReaderConfiguration(
        await ReaderPreferences.load(),
      );
    } catch (_) {
      preferences = const ReaderPreferences();
    }
    if (preferences.useCustomImage) {
      var imageExists = false;
      try {
        imageExists = await ReaderBackgroundStore.instance.exists(
          preferences.customImagePath,
        );
      } catch (_) {
        imageExists = false;
      }
      if (!imageExists) {
        preferences = preferences.copyWith(
          useCustomImage: false,
          clearCustomImagePath: true,
          clearCustomBackground: true,
        );
        try {
          await preferences.save();
        } catch (_) {
          // Still show the previous preset for this reader session.
        }
      }
    }
    if (!mounted) return;
    _setState(() {
      _preferences = preferences;
      _preferencesReady = true;
      if (preferences.themePreset != ReaderThemePreset.dark) {
        _dayTheme = preferences.themePreset;
      }
    });
    _syncDesktopShell();
    if (_controlsVisible) _loadReaderMenuData();
    _syncVolumeKeyEnabled();
    _syncEinkRefreshMode();
    await _loadFont(preferences.fontPath);
    await _loadTitleFont(preferences.style.text('titleFont'));
    if (!mounted) return;
    _applyDeviceSettings();
    if (_deviceActive) unawaited(_refreshDevice());
  }

  Future<void> _refreshDevice() async {
    if (!_preferencesReady || !_deviceActive || _chapters.isEmpty) return;
    final generation = ++_deviceGeneration;
    final status = await _device.start(
      followSystem: _preferences.followSystemBrightness,
      brightness: _preferences.brightness,
    );
    if (!mounted || generation != _deviceGeneration || !_deviceActive) return;
    _setState(() {
      _deviceAvailable = status != null;
      if (status != null) _deviceStatus = status;
    });
    if (status != null) {
      _deviceSubscription ??= _device.changes.listen((status) {
        if (mounted && _appActive) _setState(() => _deviceStatus = status);
      }, onError: (Object _) {});
    }
    // 进入阅读器即按偏好应用常亮(否则只有动过设置才生效)。
    unawaited(
      _device.keepScreenOn(
        _autoRead.isActive ||
            _menuSettings.integer(
                  'keep_light',
                  _preferences.keepScreenOn ? -1 : 0,
                ) !=
                0,
      ),
    );
  }

  Future<void> _loadFont(String path) async {
    final generation = ++_fontGeneration;
    try {
      final family = await ReaderFonts.load(path);
      if (!mounted || generation != _fontGeneration) return;
      _setState(() => _fontFamily = family);
    } on ReaderFontLimitException {
      if (!mounted || generation != _fontGeneration) return;
      _setState(() => _fontFamily = null);
      _showMessage('已导入字体过多，重启应用后可继续更换字体');
    } catch (_) {
      if (!mounted || generation != _fontGeneration) return;
      _setState(() {
        _fontFamily = null;
        _preferences = _preferences.copyWith(fontPath: '', fontName: '');
        _preferencesDirty = true;
      });
      _showMessage('字体无法读取，已使用系统字体');
    }
  }

  Future<ReaderFont?> _pickFont() async {
    final font = await _device.pickFont();
    if (font == null) return null;
    try {
      await ReaderFonts.load(font.path);
    } on ReaderFontLimitException {
      if (mounted) _showMessage('已导入字体过多，重启应用后可继续更换字体');
      return null;
    }
    return font;
  }

  Future<ReaderBackgroundImage?> _pickBackgroundImage() async {
    final image = await _device.pickBackgroundImage();
    if (image == null) return null;
    return image;
  }

  Future<void> _deleteBackgroundImage(String path) async {
    await _savePreferences();
    await _device.deleteBackgroundImage(path);
  }

  Future<void> _savePreferences({bool applyKeepScreenOn = true}) async {
    if (applyKeepScreenOn) {
      _syncKeepLight();
      unawaited(
        _device.keepScreenOn(
          _autoRead.isActive ||
              _menuSettings.integer(
                    'keep_light',
                    _preferences.keepScreenOn ? -1 : 0,
                  ) !=
                  0,
        ),
      );
    }
    if (!_preferencesReady || !_preferencesDirty) return;
    final snapshot = _preferences;
    _preferencesDirty = false;
    try {
      await snapshot.save();
      await ReaderStyleStore.instance.saveForBook(widget.bookId, snapshot);
    } catch (_) {
      _preferencesDirty = true;
      if (mounted) _showMessage('设置保存失败，请重试');
    }
  }

  void _dismissPageBoundaryNotice() {
    if (_pageBoundaryNotice) _dismissReaderNotice();
  }

  void _showMessage(String message, {bool pageBoundary = false}) {
    _pageBoundaryNotice = pageBoundary;
    // Only the solid panel spans the viewport. The enclosing controls Column
    // also contains the right-hand listen/video buttons and their empty space.
    final classic = AppUiScope.isClassic(context);
    if (classic) {
      _readerNotice?.close();
      _readerNotice = null;
      _readerToastTimer?.cancel();
      _readerNoticeClassic = true;
      _setState(() {
        _readerToastImmediateDismiss = false;
        _readerToastMessage = message;
      });
      _readerToastTimer = Timer(const Duration(seconds: 2), () {
        if (!mounted) return;
        _setState(() {
          _readerToastMessage = null;
          _readerNoticeClassic = null;
          _pageBoundaryNotice = false;
        });
      });
      return;
    }
    final capsule = _readerCapsuleKey.currentContext?.findRenderObject();
    final hasCapsule =
        capsule is RenderBox && capsule.hasSize && capsule.size.height > 0;
    final controls = (hasCapsule ? _bottomControlsKey : _classicControlsKey)
        .currentContext
        ?.findRenderObject();
    final clearance =
        classic && _controlsVisible && controls is RenderBox && controls.hasSize
        ? math
              .min(
                controls.size.height + 12,
                math.max(12, MediaQuery.sizeOf(context).height - 160),
              )
              .toDouble()
        : 12.0;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    final notice = messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        // Keep the notice centered even when it overlaps the listen button.
        margin: EdgeInsets.fromLTRB(16, 0, 16, clearance),
      ),
    );
    _readerNotice = notice;
    _readerNoticeClassic = AppUiScope.isClassic(context);
    unawaited(
      notice.closed.then((_) {
        if (identical(_readerNotice, notice)) {
          _readerNotice = null;
          _readerNoticeClassic = null;
          _pageBoundaryNotice = false;
        }
      }),
    );
  }

  // Clear only this reader's short notice; actionable AI snackbars are owned
  // by their original flow and remain available.
  void _dismissReaderNotice() {
    _readerNotice?.close();
    _readerNotice = null;
    _readerToastTimer?.cancel();
    _readerToastTimer = null;
    final hadToast = !_readerToastImmediateDismiss;
    _readerToastImmediateDismiss = true;
    _readerToastMessage = null;
    _readerNoticeClassic = null;
    _pageBoundaryNotice = false;
    if (hadToast && mounted) {
      // didChangeDependencies is also a caller. Its own rebuild already
      // schedules this element; setState here only marks the changed overlay.
      _setState(() {});
    }
  }

  void _changeBrightness(double value, {bool followSystem = false}) {
    _preferencesDirty = true;
    final generation = ++_brightnessGeneration;
    _setState(
      () => _preferences = _preferences.copyWith(
        brightness: value,
        followSystemBrightness: followSystem,
      ),
    );
    unawaited(
      _device.setBrightness(followSystem: followSystem, brightness: value).then(
        (applied) {
          if (!applied && mounted && generation == _brightnessGeneration) {
            _showMessage('暂时无法调整亮度，请重新进入阅读界面');
          }
        },
      ),
    );
  }

  void _toggleControls() {
    if (_desktopImmersive) {
      _showDesktopExitHint();
      return;
    }
    if (_autoRead.isActive && !_controlsVisible) {
      unawaited(_showAutoReadSheet());
      return;
    }
    if (!_controlsVisible) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
    }
    _setControlsVisible(!_controlsVisible);
    if (_controlsVisible) _loadReaderMenuData();
  }

  void _setControlsVisible(bool visible) {
    if (visible) _pauseAutoTurn();
    if (visible != _controlsVisible) _dismissReaderNotice();
    if (!visible) {
      _cancelVideoOpen();
      _finishChapterPreview();
    }
    _setState(() => _controlsVisibility.value = visible);
    if (_reduceReaderMotion || _effectivePreset.isEink) {
      _chrome.value = visible ? 1 : 0;
    } else if (visible) {
      unawaited(_chrome.forward());
    } else {
      unawaited(_chrome.reverse());
    }
    _syncVolumeKeyEnabled();
    if (!visible) _resumeAutoReadAfterMenu();
  }

  /// 点击区域九宫格分发：按点按位置取九宫格动作执行。
  void _handleTapZone(Offset position, BoxConstraints constraints) {
    final action = readerTapZoneActionAt(
      zones: _preferences.tapZones,
      dx: position.dx,
      dy: position.dy,
      width: constraints.maxWidth,
      height: constraints.maxHeight,
    );
    switch (action) {
      case ReaderTapZoneAction.none:
        break;
      case ReaderTapZoneAction.menu:
        _toggleControls();
      case ReaderTapZoneAction.prevPage:
        _takeOverListening();
        unawaited(_turnPage(-1));
      case ReaderTapZoneAction.nextPage:
        _takeOverListening();
        unawaited(_turnPage(1));
      case ReaderTapZoneAction.prevChapter:
        unawaited(_prev());
      case ReaderTapZoneAction.nextChapter:
        unawaited(_next());
      case ReaderTapZoneAction.toc:
        unawaited(_showDirectory());
      case ReaderTapZoneAction.bookmark:
        unawaited(_addCurrentBookmark());
      case ReaderTapZoneAction.editContent:
        unawaited(_editReaderContent());
      case ReaderTapZoneAction.toggleReplacement:
        unawaited(
          ReaderStyleStore.instance
              .updateBook(widget.bookId, {
                'useReplaceRule': !ReaderStyleStore.instance
                    .book(widget.bookId)
                    .flag('useReplaceRule', true),
              })
              .then((_) => _reloadReaderContentSettings()),
        );
      case ReaderTapZoneAction.search:
        unawaited(_showFullSearch());
      case ReaderTapZoneAction.syncProgress:
        unawaited(
          _persistProgress().then((_) {
            if (mounted) _showMessage('阅读进度已保存');
          }),
        );
      case ReaderTapZoneAction.toggleNarration:
        if (!AudioPlaybackScope.togglePlayback(context, widget.bookId)) {
          unawaited(_openListening());
        }
      case ReaderTapZoneAction.previousParagraph:
        unawaited(_readerNarrationParagraph(-1));
      case ReaderTapZoneAction.nextParagraph:
        unawaited(_readerNarrationParagraph(1));
    }
  }

  void _previewPreferences(
    ReaderPreferences preferences, {
    bool desktopFontChange = false,
  }) {
    if (!preferences.showVideoButton ||
        preferences.videoChapterSync != _preferences.videoChapterSync) {
      _cancelVideoOpen();
    }
    // Each reflow rounds to a line boundary. Reusing the original source
    // offset avoids walking up the text on successive zoom in/out cycles.
    final layout = _chapterLayout;
    final anchor = _desktopFontAnchor;
    if (desktopFontChange && !_paged && !_nativeEpub && layout != null) {
      if (anchor != null && anchor.generation == _loadGeneration) {
        _textOffset = layout.displayOffsetForSource(anchor.source);
      } else {
        _captureScrollProgress(updateTextOffset: true);
        _desktopFontAnchor = (
          generation: _loadGeneration,
          source: layout.sourceOffsetForDisplay(_textOffset),
        );
      }
    } else {
      _desktopFontAnchor = null;
      if (!_settingsPreviewActive) {
        _captureScrollProgress(updateTextOffset: true);
      } else if (_settingsPreviewSourceOffset case final source?) {
        _textOffset = layout?.displayOffsetForSource(source) ?? _textOffset;
      }
    }
    _preferencesDirty = true;
    final titleFontChanged =
        preferences.style.text('titleFont') !=
        _preferences.style.text('titleFont');
    final fontChanged = preferences.fontPath != _preferences.fontPath;
    final intervalChanged =
        preferences.einkRefreshInterval != _preferences.einkRefreshInterval;
    final refreshModeChanged =
        preferences.einkRefreshMode != _preferences.einkRefreshMode;
    final joinChanged =
        preferences.scrollChapterMode != _preferences.scrollChapterMode;
    final commentsChanged =
        preferences.showParagraphBubbles != _preferences.showParagraphBubbles;
    final autoReadModeChanged =
        preferences.autoReadPageMode != _preferences.autoReadPageMode;
    if (autoReadModeChanged) _resetAutoRead();
    _setState(() {
      if (joinChanged) _chapterLayout = null;
      _preferences = preferences.normalized();
      if (_preferences.themePreset != ReaderThemePreset.dark) {
        _dayTheme = _preferences.themePreset;
      }
      // 刷新间隔或刷新模式改变时清零计数，避免沿用旧阈值导致久不刷新或立刻刷新。
      if (intervalChanged || refreshModeChanged) _einkPageCounter = 0;
      if (commentsChanged && !_preferences.showParagraphBubbles) {
        // 段评开关关闭：丢掉已加载段评和预取缓存，加载/预取/重排分支随开关跳过。
        _ideas = ChapterIdeas.empty;
        _pendingTurnIdeas = null;
        _ideasCache.clear();
        ++_ideasRevision;
      }
    });
    _autoRead.secondsPerPage = _preferences.autoTurnSeconds;
    _syncDesktopShell();
    _syncSystemBars();
    _syncVolumeKeyEnabled();
    _syncEinkRefreshMode();
    unawaited(
      _device.keepScreenOn(
        _autoRead.isActive ||
            _menuSettings.integer(
                  'keep_light',
                  _preferences.keepScreenOn ? -1 : 0,
                ) !=
                0,
      ),
    );
    if (fontChanged) unawaited(_loadFont(preferences.fontPath));
    if (titleFontChanged) {
      unawaited(_loadTitleFont(preferences.style.text('titleFont')));
    }
    if (commentsChanged && _preferences.showParagraphBubbles) {
      // Re-enabled: the ideas were dropped on the way off, fetch them again.
      unawaited(_loadIdeas(_chapter, _loadGeneration));
    }
    if (_controlsVisible) unawaited(_loadVideoMatch());
  }

  Future<void> _showTextReplacement() async {
    _pauseAutoTurn();
    _releaseSystemBarsForChildRoute();
    try {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => TextReplacementPage(store: _replacementStore),
        ),
      );
    } finally {
      _finishChildRouteNavigation();
    }
  }

  Future<void> _showAppearanceSettings({
    ReaderSettingsSection section = ReaderSettingsSection.all,
  }) async {
    _pauseAutoTurn();
    _readerPanelOpen = true;
    // The reader's own overlays retain its brightness and system-bar policy.
    // Navigation to a different page still releases that ownership.
    try {
      await showReaderSettingsSheet(
        context: context,
        initialValue: _preferences,
        onChanged: _previewPreferences,
        onPickFont: _pickFont,
        onPickBackgroundImage: _pickBackgroundImage,
        onDeleteBackgroundImage: _deleteBackgroundImage,
        deviceAvailable: _deviceAvailable,
        systemBrightness: _deviceStatus.systemBrightness,
        onBrightness: _changeBrightness,
        onBrightnessEnd: () => unawaited(_savePreferences()),
        autoRotate: _menuSettings.autoRotate,
        onAutoRotateChanged: ReaderDevice.supportsOrientation
            ? (enabled) =>
                  _changeMenuSettings(_menuSettings.withAutoRotate(enabled))
            : null,
        onFollowSystem: _followSystemBrightness,
        autoTurnActive: _autoRead.isActive,
        onRoute: _trackAutoReadPanelRoute,
        onAutoTurn: () => unawaited(_manageAutoReadFromSettings()),
        einkOverride: einkModeNotifier.value,
        oledOverride: oledActive(),
        onTextReplacement: _showTextReplacement,
        onListeningSource: _supportsReaderListening
            ? () => unawaited(_openListening(chooseSource: true))
            : null,
        initialSection: section,
        onPresets: () => unawaited(
          showReaderPresetsSheet(
            context,
            bookId: widget.bookId,
            preferences: _preferences,
            onChanged: _previewPreferences,
          ),
        ),
        onAdvanced: () => unawaited(
          showReaderAdvancedStyleSheet(
            context,
            preferences: _preferences,
            onChanged: _previewPreferences,
            onPickImage: _pickBackgroundImage,
            onPickFont: _pickFont,
          ),
        ),
        onPreviewChanged: _setSettingsPreview,
        onMarks: AppUiScope.isClassic(context)
            ? null
            : () => unawaited(_showBookmarks()),
      );
    } finally {
      if (mounted) {
        _setSettingsPreview(false);
        _releaseReaderPanelIfCurrent();
        // didChangeDependencies releases panel ownership after reverse motion.
        _maybeEinkRefresh();
        await _savePreferences();
      }
    }
  }

  void _setSettingsPreview(bool active) {
    if (!mounted || _settingsPreviewActive == active) return;
    final revision = ++_settingsPreviewRevision;
    if (active) {
      _saveTimer?.cancel();
      _captureScrollProgress(updateTextOffset: true);
      _setState(() {
        _settingsPreviewSourceOffset =
            _chapterLayout?.sourceOffsetForDisplay(_textOffset) ?? _textOffset;
        _settingsPreviewActive = true;
      });
      return;
    }
    _setState(() => _settingsPreviewActive = false);
    final generation = _loadGeneration;
    // Keep the fixed anchor until the last pending preview has laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          revision != _settingsPreviewRevision ||
          generation != _loadGeneration) {
        return;
      }
      _settingsPreviewSourceOffset = null;
      // A cached layout may already be installed while the scroll controller
      // still holds pixels from the previous font size. Keep the text anchor
      // from the preview and let the pending restore save it after the jump.
      if (!_progressReady || _layoutInTransition) return;
      unawaited(_persistProgress());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 跟随系统：在跟随与手动之间切换，亮度取当前系统值或用户值。
  void _followSystemBrightness() {
    _changeBrightness(
      _preferences.followSystemBrightness
          ? _deviceStatus.systemBrightness ?? _preferences.brightness
          : _preferences.brightness,
      followSystem: !_preferences.followSystemBrightness,
    );
    unawaited(_savePreferences());
  }

  void _toggleNightTheme() {
    // 全局墨水屏覆盖显示，点夜间不会有任何可见变化，先提示而非静默无响应。
    if (einkModeNotifier.value) {
      _showMessage('全局墨水屏已开启，先在 设置 → 外观 换成其它主题');
      return;
    }
    // OLED 同理：阅读背景被全局纯黑接管，点夜间看不出变化。
    if (oledActive()) {
      _showMessage('全局 OLED 纯黑已开启，先在 设置 → 外观 关闭它再切换背景');
      return;
    }
    final nextPreset = _preferences.themePreset == ReaderThemePreset.dark
        ? _dayTheme
        : ReaderThemePreset.dark;
    _previewPreferences(
      _preferences.copyWith(
        themePreset: nextPreset,
        clearCustomBackground: true,
      ),
    );
    unawaited(_savePreferences());
  }

  Future<void> _showCache() async {
    _pauseAutoTurn();
    _readerPanelOpen = true;
    _setControlsVisible(false);
    final preset = _effectivePreset;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        builder: (context) => RawSystemInsets(
          child: ChapterCacheSheet(
            book: _cachedBook,
            readingOrder: _chapters,
            currentIndex: _index,
            cache: _diskCache,
            loader: _fetchChapter,
            onContentAvailable: _onChapterContentAvailable,
            shell: ChapterCacheShell.reader,
            readerPreset: preset,
          ),
        ),
      );
    } finally {
      _releaseReaderPanelIfCurrent();
      _tocCachedIdsFuture = null;
      if (mounted) _setState(() {});
    }
  }
}
