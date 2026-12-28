import '../widgets/app_popup_menu.dart';
import '../widgets/tablet_layout.dart';

import 'package:flutter/gestures.dart';

import '../services/desktop_platform.dart';
import '../services/audio_floating_routes.dart';
import '../widgets/desktop_chapter_sidebar.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/reader/desktop_reader_top_bar.dart';
import '../widgets/reader/desktop_reader_layout.dart';
import '../widgets/reader/reader_tap_zone_sheet.dart';
import '../widgets/audio/default_voice_sheet.dart';
import 'legado_http_tts_page.dart';
import 'system_tts_settings_page.dart';
import '../widgets/reader/settings/reader_font_picker_sheet.dart';

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' show ColorFilter, ImageFilter;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/book_comment.dart';
import '../platform/display_safe_area.dart';
import '../models/chapter_ideas.dart';
import '../models/audio_extra.dart';
import '../models/comment_reply.dart';
import '../models/media_item.dart';
import '../models/book_detail.dart';
import 'author_page.dart';
import '../models/shuqi_book.dart';
import 'shuqi_detail_page.dart';
import '../models/reader_video_match.dart';
import '../models/media_id.dart';
import '../services/backend_transport.dart' show BackendRequest;
import '../services/platform_capabilities.dart';
import '../services/player_history.dart';
import '../services/plugin_manager.dart';
import '../services/video_catalogue.dart';
import '../widgets/reader/reader_book_end_sheet.dart';
import '../widgets/reader/reader_video_button.dart';
import '../widgets/reader/reader_listen_button.dart';
import '../widgets/reader/txt_toc_resplit_sheet.dart';
import 'player_page.dart';
import '../services/api_client.dart';
import '../services/user_facing_error.dart';
import '../services/app_theme.dart';
import '../services/theme_package.dart';
import '../widgets/theme_backdrop.dart';
import '../services/app_links.dart';
import '../services/chapter_cache_store.dart';
import '../services/chapter_request_tracker.dart';
import '../services/ai_reading/ai_chapter_snapshot.dart';
import '../services/ai_reading/ai_comment_hints.dart';
import '../services/ai_reading/ai_controller.dart';
import '../services/ai_reading/ai_coordinator.dart';
import '../services/ai_reading/ai_feedback.dart';
import '../services/ai_reading/ai_models.dart';
import '../services/chapter_text_formatter.dart';
import '../services/text_replacement_engine.dart';
import '../services/text_replacement_store.dart';
import '../services/imported_book_store.dart';
import '../services/local_txt_resplitter.dart';
import '../services/library_store.dart';
import '../services/legado_http_tts_rule.dart';
import '../services/legado_http_tts_store.dart';
import '../services/listening_session.dart';
import '../services/reader_device.dart';
import '../services/reader_background_store.dart';
import '../services/reader_background_textures.dart';
import '../services/reader_follow_poll.dart';
import '../widgets/reader/eink_reading.dart';
import '../widgets/reader/reader_player_pill.dart';
import '../widgets/reader/reader_listen_capsule.dart';
import '../widgets/reader/reader_narration_visibility.dart';
import '../widgets/reader/reader_sync_pill.dart';
import '../services/eink_refresh.dart';
import '../services/fair_memory.dart';
import '../services/haptic_preferences.dart';
import '../services/volume_key.dart';
import '../services/reader_bookmark_store.dart';
import '../services/playlet_share.dart';
import '../services/reader_full_search.dart';
import '../services/reader_search_options.dart';
import '../services/reader_history.dart';
import '../services/reader_chapter_order.dart';
import '../services/audio_preferences.dart';
import '../services/drama_feature_preferences.dart';
import '../services/reader_preferences.dart';
import '../services/reader_menu_settings.dart';
import '../services/reader_style_store.dart';
import '../services/reader_highlight_rules.dart';
import '../services/reader_content_config.dart';
import '../services/reader_characters.dart';
import '../services/reader_ai_features.dart';
import '../services/reader_config_values.dart';
import '../services/reader_epub_document.dart';
import '../services/reader_epub_projection.dart';
import '../widgets/reader/reader_epub_surface.dart';
import '../widgets/reader/reader_character_sheet.dart';
import '../widgets/reader/reader_ai_features_sheet.dart';
import '../models/text_replacement_rule.dart';
import '../widgets/reader/reader_presets_sheet.dart';
import '../widgets/reader/reader_advanced_style_sheet.dart';
import '../widgets/reader/reader_configurable_tips.dart';
import '../widgets/reader/reader_more_config_sheet.dart';
import '../widgets/reader/reader_menu_settings_sheet.dart';
import '../widgets/reader/reader_floating_rail.dart';
import '../widgets/reader/reader_content_settings_sheet.dart';
import '../widgets/reader/settings/reader_turn_settings.dart';
import '../services/reader_auto_read.dart';
import '../services/reader_tap_zones.dart';
import '../services/reader_underline_store.dart';
import '../services/shelf_store.dart';
import '../services/shuqi_reader_source.dart';
import '../services/shelf_toggle.dart';
import '../services/system_tts.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/chapter_cache_sheet.dart';
import '../widgets/system_insets_scope.dart';
import '../widgets/reader/reader_appearance_sheet.dart';
import '../widgets/reader/reader_bubble.dart';
import '../widgets/reader/reader_chapter_layout.dart';
import '../widgets/reader/reader_joined_scroll.dart';
import '../widgets/reader/cue_index.dart';
import '../widgets/reader/reader_bookmarks_panel.dart';
import '../widgets/reader/reader_book_notes.dart';
import '../widgets/reader/reader_underline_editor.dart';
import '../widgets/reader/reader_chrome.dart';
import '../widgets/reader/reader_classic_chrome.dart';
import '../widgets/reader/reader_classic_more_sheet.dart';
import '../widgets/reader/reader_toast.dart';
import '../widgets/reader/reader_bookmark_ribbon.dart';
import '../widgets/reader/reader_bookmark_pull.dart';
import '../widgets/reader/reader_full_search_panel.dart';
import '../widgets/reader/reader_find_panel.dart';
import '../widgets/reader/reader_controls.dart';
import '../widgets/reader/reader_cutout_insets.dart';
import '../widgets/reader/reader_directory_sheet.dart';
import '../widgets/reader/reader_illustration.dart';
import '../widgets/reader/reader_rule_rendering.dart';
import '../widgets/reader/reader_ideas_panel.dart';
import '../widgets/reader/reader_ideas_sheet.dart';
import '../widgets/reader/reader_page_curl.dart';
import '../widgets/reader/reader_page_ripple.dart';
import '../widgets/reader/reader_paged_view.dart';
import '../widgets/reader/reader_auto_read_sheet.dart';
import '../services/reader_auto_read_speed.dart';
import '../widgets/reader/reader_paragraph_menu.dart';
import 'ai_reading/ai_edit_detail_sheet.dart';
import 'ai_reading/feedback/ai_missed_sheet.dart';
import 'ai_reading/ai_reader_sheet.dart';
import '../widgets/ai_reading/ai_ui.dart';
import '../widgets/reader/reader_status_bar.dart';
import '../widgets/reader/reader_text_selection.dart';
import '../widgets/reader/reader_theme.dart';
import '../widgets/reader/reader_custom_background.dart';
import '../widgets/reader/settings/reader_settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'audio_page.dart';
import 'text_replacement_page.dart';
import 'detail_page.dart';

part 'reader/reader_page_fields.dart';
part 'reader/reader_page_toc.dart';
part 'reader/reader_page_listening.dart';
part 'reader/reader_page_auto_read.dart';
part 'reader/reader_page_listening_launch.dart';
part 'reader/reader_page_selection.dart';
part 'reader/reader_page_selection_overlay.dart';
part 'reader/reader_page_chapter_loading.dart';
part 'reader/reader_page_ideas.dart';
part 'reader/reader_page_preferences.dart';
part 'reader/reader_page_configuration.dart';
part 'reader/reader_page_epub.dart';
part 'reader/reader_page_navigation.dart';
part 'reader/reader_page_book_panel.dart';
part 'reader/reader_page_book_end.dart';
part 'reader/reader_page_full_search.dart';
part 'reader/reader_page_progress.dart';
part 'reader/reader_page_build.dart';
part 'reader/reader_page_desktop.dart';
part 'reader/reader_page_desktop_history.dart';
part 'reader/reader_page_desktop_settings.dart';
part 'reader/reader_page_content.dart';
part 'reader/reader_page_joined_content.dart';
part 'reader/reader_page_video.dart';
part 'reader/reader_page_menu_players.dart';

typedef ChapterTextLoader = Future<String> Function(Chapter chapter);
typedef _LoadedChapter = ({String text, bool fetched});

/// Loads a chapter's paragraph ideas (段评).
typedef ChapterIdeasLoader = Future<ChapterIdeas> Function(String itemId);

/// Resolves the comment bodies for one paragraph's idea bucket. [cursor] is
/// the previous page's offset while paging, null on the first request.
typedef ParagraphCommentResolver =
    Future<BookCommentPage> Function(
      String itemId,
      ParagraphIdeas paragraph,
      String? cursor,
    );

class ReaderPage extends StatefulWidget {
  final String bookId;
  final String title;
  final String cover;
  final List<Chapter> chapters;
  final int startIndex;

  /// Start narration once, after restoring the first visible reading position.
  final bool listenOnOpen;

  /// Disable Fanqie-specific online reader actions (comments, listening/video,
  /// manual downloads and share). This is not a source identifier or a blanket
  /// disk-cache switch: imported files stay local, while Shuqi uses its own
  /// loader and source-scoped encrypted automatic cache.
  final bool localOnly;
  final ChapterTextLoader? chapterLoader;

  /// Whether the current source loader can explicitly refetch online content.
  /// Defaults to the built-in online reader policy. Other online sources opt
  /// in independently from [localOnly], which controls Fanqie-only actions.
  /// Offline entry points must pass false even if they reuse an online ID.
  final bool? canRefreshChapter;
  final ReaderStore? readerStore;
  final ReaderBookmarkStore? bookmarkStore;
  final ChapterCache? chapterCache;
  final ReaderDevice? readerDevice;
  final ReaderImageProviderFactory? imageProviderFactory;

  /// Local 划线 storage. Defaults to the device-wide box.
  final ReaderUnderlineStore? underlineStore;
  final TextReplacementStore? replacementStore;
  final TextReplacementEngine? replacementEngine;

  /// Paragraph ideas for the current chapter. When both this and
  /// [commentResolver] are null the reader fetches them itself, unless a
  /// [chapterCache] was injected (an injected cache marks the caller as
  /// driving its own data).
  final ChapterIdeasLoader? ideasLoader;

  /// Resolves one paragraph's comment bodies. See [ParagraphCommentResolver].
  final ParagraphCommentResolver? commentResolver;

  /// 加入书架时用的条目（issue #103）。详情页传入原 `MediaItem`，书架卡片因此
  /// 保留作者/徽标等字段；其他入口省略，按 [bookId]/[title]/[cover] 兜底成小说。
  final MediaItem? shelfItem;
  final BookDetail? bookDetail;
  final Future<BookDetail> Function()? bookDetailLoader;

  const ReaderPage({
    super.key,
    required this.bookId,
    required this.title,
    this.cover = '',
    required this.chapters,
    required this.startIndex,
    this.localOnly = false,
    this.listenOnOpen = false,
    this.chapterLoader,
    this.canRefreshChapter,
    this.readerStore,
    this.bookmarkStore,
    this.chapterCache,
    this.readerDevice,
    this.imageProviderFactory,
    this.ideasLoader,
    this.commentResolver,
    this.shelfItem,
    this.bookDetail,
    this.bookDetailLoader,
    this.underlineStore,
    this.replacementStore,
    this.replacementEngine,
  });

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

// Note: 菜单覆盖层与正文布局分离；见
// .agents/notes/implemented/feature/2026-09-10-reader-interface.md
class _ReaderPageState extends State<ReaderPage>
    with TickerProviderStateMixin, WidgetsBindingObserver, _ReaderPageFields {
  /// Calls [setState] on behalf of the logic split into the `reader/` parts.
  ///
  /// Those extensions are methods of this State at runtime, but the analyzer
  /// does not model that and rejects `setState` inside them as a protected
  /// member use, so they call through here instead.
  void _setState(VoidCallback fn) => setState(fn);

  @visibleForTesting
  ReaderPreferences get debugPreferences => _preferences;

  @visibleForTesting
  bool get debugPreferencesReady => _preferencesReady;

  @visibleForTesting
  ReaderPreferences get debugDisplayPreferences => _displayPreferences;

  @visibleForTesting
  Color get debugEffectiveBackgroundColor => _effectiveBackgroundColor;

  bool _autoReadDisposed = false;
  late final VoidCallback _desktopFullscreenListener = _syncDesktopImmersion;
  late final VoidCallback _autoReadChangedListener = _onAutoReadChanged;
  late final VoidCallback _ruleConfigurationChangedListener =
      _onRuleConfigurationChanged;
  late final VoidCallback _readerAiFeaturesChangedListener =
      _onReaderAiFeaturesChanged;
  late final VoidCallback _underlineStoreChangedListener =
      _onUnderlineStoreChanged;

  late final ReaderAutoReadEngine _autoRead = ReaderAutoReadEngine(
    vsync: this,
    viewportHeight: _autoReadViewportHeight,
    canAdvance: _canAutoReadAdvance,
    onAdvance: _advanceAutoRead,
    onDiscretePage: _autoReadDiscretePage,
  )..addListener(_autoReadChangedListener);

  Future<void> _onReplacementChanged() async {
    if (!mounted || _loading || _error != null) return;
    _closeSearchSession();
    final generation = ++_replacementGeneration;
    final loadGeneration = _loadGeneration;
    final chapter = _chapter;
    _captureScrollProgress();
    final text = _chapterCache[chapter.itemId] ?? _content;
    final content = text == _content
        ? _chapterContent
        : ChapterContent.fromCacheText(text);
    final legacyRefresh = text != _content && !_chapterContent.hasImages;
    final position = _needsRestore
        ? _savedPosition
        : <String, dynamic>{
            'chapterId': chapter.itemId,
            'positionVersion': legacyRefresh ? 1 : 2,
            'textOffset': legacyRefresh
                ? _chapterLayout?.legacyOffsetForText(_textOffset) ??
                      _textOffset
                : _chapterLayout?.sourceOffsetForDisplay(_textOffset) ??
                      _textOffset,
          };
    final result = await _replaceContent(content, chapter.title);
    if (!mounted ||
        generation != _replacementGeneration ||
        loadGeneration != _loadGeneration) {
      return;
    }
    setState(() {
      _content = text;
      _chapterContent = content;
      _replacement = result;
      _savedPosition = position;
      _narrationRange = null;
      _locationHighlight = null;
      _selection = null;
      _selectionBarOpen = false;
      _chapterLayout = null;
      _needsRestore = true;
      _progressReady = false;
    });
    if (result.error != null) _showMessage('本章替换失败，已显示原文：${result.error}');
  }

  /// 10Hz 跟随轮询，只在有本书的听书会话且前台时运行。见 [_followPollTick]。
  late final ReaderFollowPoll _followPoll = ReaderFollowPoll(
    _followPollTick,
    () => _appActive && ListeningSession.instance.matchesBook(widget.bookId),
  );

  /// 字幕与正文之间的噪声字符：各类标点和空白。两边在全/半角、省略号写法
  /// 上经常不一致，精确匹配失败后要靠剥掉这些再比一次。
  ///
  /// 与 [CueIndex.cueNoise] 是同一份规则 —— 对照表和这里的兜底搜索必须用同
  /// 一套口径，否则一句在表里能对上、兜底却对不上。
  static final _cueNoise = CueIndex.cueNoise;

  /// 在 [text] 里找剥掉噪声后的 [needle]，返回原串的下标区间。
  static ({int start, int end})? _strippedIndex(String text, String needle) {
    final chars = <String>[];
    final origin = <int>[];
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (_cueNoise.hasMatch(ch)) continue;
      chars.add(ch);
      origin.add(i);
    }
    final at = chars.join().indexOf(needle);
    if (at < 0) return null;
    return (start: origin[at], end: origin[at + needle.length - 1] + 1);
  }

  void _onListeningTick() {
    if (!mounted) return;
    final session = ListeningSession.instance;
    // A visual update deferred during system TTS should land as soon as the
    // voice stops or pauses; otherwise the page silently stays on old text.
    if (_aiDeferredForListening &&
        (!session.playing ||
            !session.matchesBook(widget.bookId) ||
            !session.matchesChapter(_chapter.itemId))) {
      _aiDeferredForListening = false;
      unawaited(_onAiChanged());
    }
    final playing = session.playing && session.matchesBook(widget.bookId);
    if (playing && !_listenWasPlaying) {
      // 官方 onPlayResume（AudioSyncReaderController.java:381）恢复播放时
      // 立刻恢复跟随，不受手动翻页那 15 秒闩锁影响。
      _listenFollowPausedUntil = DateTime.fromMillisecondsSinceEpoch(0);
    }
    _listenWasPlaying = playing;
    _followPoll.sync();
    // 会话起停时即使高亮不变，也要重建双击跳读手势。
    final armed = _listenDoubleTapArmed;
    if (armed != _doubleTapArmed) {
      setState(() => _doubleTapArmed = armed);
    }
    final layout = _chapterLayout;
    final narration = layout == null ? null : _narrationLayoutRange(layout);
    _syncNarrationHighlight(narration);
    // 翻页**只**由 [_followPollTick] 负责：它按句内插值寻址到正在读的那个
    // 字。这条 1Hz 通知原来也翻，但锚的是句首；一句跨页时两路各拽一头，
    // 于是就出现每秒回闪一页。这里只剩「朗读读完本章 → 跟到下一章」。
    if (!_routeCurrent ||
        !_appActive ||
        !_preferences.listeningFollow ||
        // 没按过定位键就是不跟随：老逻辑只认偏好，开着重播就会自己翻页。
        !session.followArmed ||
        _loading ||
        _changingChapter ||
        _error != null) {
      return;
    }
    if (DateTime.now().isBefore(_listenFollowPausedUntil)) return;
    if (!session.playing || !session.matchesBook(widget.bookId)) return;
    if (!session.matchesChapter(_chapter.itemId)) {
      // 真人讲书会按时间轴把当前音频章节别名成原著章节；跟随要翻到的是
      // 原著那一章，而不是音频章节 id。
      final next = _chapters.indexWhere(
        (c) => c.itemId == session.readerChapterId,
      );
      // 控制栏展开 / 自动翻页中的闸门由 [_jumpToChapter] 自己再查一遍。
      if (next >= 0) unawaited(_jumpToChapter(next, followListening: true));
    }
  }

  /// Height of the reader's own bottom toolbar (目录/夜间/听书/设置) as measured
  /// on device, including its safe-area inset. The paragraph action bar keeps
  /// clear of it so a long press near the page foot flips above the line
  /// instead of landing on top of the controls.
  static const _bottomBarHeight = 74.0;

  /// Gap between the selection's last line bottom and the bar's arrow tip:
  /// the end caret's dot protrudes 6dp, plus 4dp of air.
  static const _barSelectionClearance = 10.0;

  @override
  void initState() {
    super.initState();
    _sourceChapters = widget.chapters;
    _chapters = _sourceChapters;
    _index = _chapters.isEmpty
        ? 0
        : widget.startIndex.clamp(0, _chapters.length - 1);
    DramaFeaturePreferences.visibility.addListener(_onDramaChanged);
    _chrome = AnimationController(
      vsync: this,
      duration: WenkuMotion.enter,
      reverseDuration: WenkuMotion.exit,
    );
    VolumeKeyService.instance.setOnVolumeKey(_onVolumeKey);
    _syncVolumeKeyEnabled();
    // 官方默认跟随：起播时（d.java:143-151）页面会自动同步到朗读处。阅读页
    // 可能是在起播之后才打开的，补上这一次。
    ListeningSession.instance.followIfPlaying(widget.bookId);
    ListeningSession.instance.addListener(_onListeningTick);
    // 双击跳读的开关只在会话通知里算，而暂停的会话永远不发通知：开书前就
    // 已经暂停（或者从未播过）时手势得先就位。initState 里不能 setState，
    // 直接赋值。
    _doubleTapArmed = _listenDoubleTapArmed;
    // 迷你栏的跟随键靠这个函数决定是否可点，而它挂在 Overlay 上、不随本页
    // 重建；initState 正处于构建阶段，同步广播会撞上 markNeedsBuild 断言，
    // 所以推到帧后再注册。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ListeningSession.instance.jumpToPlaybackHandler =
            _jumpToPlaybackPosition;
      }
    });
    // 跟随用 10Hz 轮询，不走 ListeningSession 的 1Hz 通知（只在结构性变化时
    // 才来，而且不管翻页）；会话/前台变化时由 [_followPoll.sync] 启停定时器。
    _replacementStore.changes.addListener(_onReplacementChanged);
    AiReadingController.instance.addListener(_onAiChanged);
    WidgetsBinding.instance.addObserver(this);
    // 小米公平运行内存：KILL 广播到达时刷一次阅读进度，避免被杀丢进度。
    _unregisterFairMemoryFlush = FairMemoryService.instance
        .registerFlushHandler(_persistProgress);
    _appActive =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _deviceActive =
        _appActive ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.inactive;
    _followPoll.sync();
    _lastEinkRefreshChapterId = _chapters.isEmpty ? null : _chapter.itemId;
    EinkRefreshService.instance.flashRequest.addListener(_onEinkFlashRequest);
    einkModeNotifier.addListener(_onEinkModeChanged);
    _scrollController.addListener(_onScroll);
    _bookmarkStore.changes.addListener(_refreshPageBookmarks);
    _listenedUnderlineStore = _underlineStore;
    _listenedUnderlineStore!.changes.addListener(
      _underlineStoreChangedListener,
    );
    unawaited(_refreshPageBookmarks());
    _preferencesFuture = _loadPreferences();
    if (isMediaDesktop) {
      ShelfStore.instance.listenable.addListener(_onDesktopShelfChanged);
    }
    if (_sourceChapters.isEmpty) {
      _loading = false;
      _error = '暂无可阅读章节';
    } else {
      if (isWindowsDesktop) _syncDesktopShell();
      if (_usesChapterDiskCache) {
        unawaited(_ensureCatalog().catchError((_) {}));
      }
      unawaited(_initializeChapterOrder());
    }
  }

  @override
  void didUpdateWidget(covariant ReaderPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldUnderlineStore =
        oldWidget.underlineStore ?? ReaderUnderlineStore.instance;
    final nextUnderlineStore = _underlineStore;
    if (!identical(oldUnderlineStore, nextUnderlineStore)) {
      oldUnderlineStore.changes.removeListener(_underlineStoreChangedListener);
      _listenedUnderlineStore = nextUnderlineStore;
      nextUnderlineStore.changes.addListener(_underlineStoreChangedListener);
    }
    if (oldWidget.bookId != widget.bookId) {
      _desktopComments = null;
      _resetDesktopNavigation();
      _stopAutoTurn();
      _tocWordCounts.clear();
    }
    if (identical(oldWidget.chapters, widget.chapters) ||
        widget.chapters.isEmpty ||
        oldWidget.chapters.isEmpty) {
      return;
    }
    _sourceChapters = widget.chapters;
    _catalogFuture = null;
    _tocCachedIdsFuture = null;
    _tocAiStatusesFuture = null;
    _tocWordCounts.clear();
    if (_usesChapterDiskCache) unawaited(_ensureCatalog().catchError((_) {}));
    unawaited(_applyChapterOrder());
  }

  bool get _reduceReaderMotion =>
      _effectivePreset.isEink || _ambientReduceReaderMotion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AudioFloatingRouteScope.configure(context, hidden: true);
    _ambientReduceReaderMotion =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context) ||
        !PerformanceScope.of(context).motion;
    if (_reduceReaderMotion) _chrome.value = _controlsVisible ? 1 : 0;
    final classic = AppUiScope.isClassic(context);
    if (_readerNoticeClassic != null && _readerNoticeClassic != classic) {
      _dismissReaderNotice();
    }
    final current = ModalRoute.isCurrentOf(context) ?? true;
    _device.updateOrientationRoute(context, (settings) {
      if (!mounted) return;
      if (settings != null) setState(() => _menuSettings = settings);
      _syncOrientation();
    });
    if (_routeCurrent != current) {
      _routeCurrent = current;
      if (!current) {
        ++_chapterPrefetchGeneration;
        _pauseAutoTurn();
        _cancelVideoOpen();
        _dismissReaderNotice();
      }
      // The ideas sheet (#57) holds immersive while it is open. Once this
      // route is current again the sheet is gone, so the hold is released
      // here — the sheet's own finally runs before this notification lands
      // (the sheet route is still present until its close animation ends),
      // and releasing there would briefly show the status bar (one flash).
      if (current) {
        _ideasSheetOpen = false;
        _readerPanelOpen = false;
        _leavingForChildRoute = false;
        _resumeAutoReadAfterMenu();
      }
      _syncSystemBars();
      _syncVolumeKeyEnabled();
      _syncEinkRefreshMode();
    }
    _syncDesktopShell();
  }

  /// 迷你听书栏的「跳到播放位置」：按键不受任何闸门限制。
  void _jumpToPlaybackPosition() {
    // 按键本身就是「回到朗读处」，回来之后要继续跟。不清闩锁的话轮询还要
    // 被挡最多 15 秒 —— 按钮点得动，跟随却是死的。
    _listenFollowPausedUntil = DateTime.fromMillisecondsSinceEpoch(0);
    _addressToPlayback();
  }

  void _onDramaChanged() {
    if (!DramaFeaturePreferences.visible) {
      _videoMatchRequest?.cancel();
      _videoMatchRequest = null;
      _videoMatchAttempt = null;
      _cancelVideoOpen();
    } else if (_controlsVisible) {
      unawaited(_loadVideoMatch());
    }
    _setState(() {});
  }

  @override
  void dispose() {
    _keepLightTimer?.cancel();
    ReaderHighlightRuleStore.instance.removeListener(
      _ruleConfigurationChangedListener,
    );
    ReaderCharacterStore.instance.removeListener(
      _ruleConfigurationChangedListener,
    );
    ReaderAiFeaturesStore.instance.removeListener(
      _readerAiFeaturesChangedListener,
    );
    ReaderCharacterStore.instance.setActiveWork(null);
    _unsubscribeChapterOrder?.call();
    _autoReadDisposed = true;
    _autoRead.removeListener(_autoReadChangedListener);
    DramaFeaturePreferences.visibility.removeListener(_onDramaChanged);
    _desktopReturnTimer?.cancel();
    _desktopFontHint?.cancel();
    _desktopExitHint?.cancel();
    if (_desktopImmersive) {
      DesktopPlatform.fullscreen.removeListener(_desktopFullscreenListener);
      if (!_desktopImmersion!.fullscreen) {
        unawaited(DesktopPlatform.instance.setFullscreen(false));
      }
    }
    _desktopHover.dispose();
    if (isMediaDesktop) {
      ShelfStore.instance.listenable.removeListener(_onDesktopShelfChanged);
      if (isWindowsDesktop) {
        DesktopShellState.clearReaderChrome(_desktopShellOwner);
      }
      if (DesktopPlatform.miniWindowMode.value ==
          DesktopMiniWindowMode.reader) {
        unawaited(DesktopPlatform.instance.exitMiniWindow());
      }
    }
    _desktopFocusNode.dispose();
    _bookmarkStore.changes.removeListener(_refreshPageBookmarks);
    (_listenedUnderlineStore ?? _underlineStore).changes.removeListener(
      _underlineStoreChangedListener,
    );
    _listenedUnderlineStore = null;
    _underlineLoadGeneration++;
    _pageBookmarksGeneration++;
    _readerToastTimer?.cancel();
    _chrome.dispose();
    _locationHighlightTimer?.cancel();
    _progressPreviewActive = false;
    _pendingChapterPreview = null;
    _pagePreviewIndex = null;
    _pagePreviewStartPage = null;
    _videoMatchRequest?.cancel();
    _videoOpenRequest?.cancel();
    _controlsVisibility.dispose();
    _readerTonesRequest?.cancel();
    _followPoll.dispose();
    _chapterRequestHandles.cancelAll();
    VolumeKeyService.instance.setOnVolumeKey(null);
    unawaited(VolumeKeyService.instance.setEnabled(false));
    ListeningSession.instance.removeListener(_onListeningTick);
    // 只清自己注册的：换章重建时新实例已经接管。
    if (ListeningSession.instance.jumpToPlaybackHandler ==
        _jumpToPlaybackPosition) {
      ListeningSession.instance.jumpToPlaybackHandler = null;
    }
    _replacementStore.changes.removeListener(_onReplacementChanged);
    AiReadingController.instance.removeListener(_onAiChanged);
    _aiRefreshTimer?.cancel();
    _aiDeferTimer?.cancel();
    _joinedAiRefreshTimer?.cancel();
    _replacementCancellation?.cancel();
    ++_replacementGeneration;
    _unregisterFairMemoryFlush?.call();
    _unregisterFairMemoryFlush = null;
    _autoRead.dispose();
    _autoReadProgress.dispose();
    WidgetsBinding.instance.removeObserver(this);
    ++_deviceGeneration;
    unawaited(_deviceSubscription?.cancel());
    // The save must not re-apply keepScreenOn after the explicit clear below,
    // or the screen would stay awake after leaving the reader.
    unawaited(_savePreferences(applyKeepScreenOn: false));
    unawaited(_device.keepScreenOn(false));
    unawaited(_device.close());
    _saveTimer?.cancel();
    _settleReadTime();
    _sessionActive = false;
    unawaited(_persistProgress(lifecycleFlush: true));
    EinkRefreshService.instance.flashRequest.removeListener(
      _onEinkFlashRequest,
    );
    einkModeNotifier.removeListener(_onEinkModeChanged);
    _einkFlashTimer?.cancel();
    _releaseEinkRefreshMode();
    _scrollController.dispose();
    _fullPageTurnController.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    // Keyboard and orientation changes invalidate a transient notice's margin.
    _dismissReaderNotice();
    _resetAutoRead();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 桌面端窗口失焦报的是 inactive，但窗口还在、内容还在跑。拿它当「退到
    // 后台」会让鼠标一点别的窗口听书跟随就停摆（见 desktopInactiveStillVisible）。
    if (state == AppLifecycleState.inactive &&
        desktopInactiveStillVisible(state)) {
      return;
    }
    debugPrint(
      '[reader-system-bars] lifecycle=${state.name} '
      'focused=$_appActive windowSession=$_deviceActive',
    );
    final resumed = state == AppLifecycleState.resumed;
    final focusRegained = resumed && !_appActive;
    if (!resumed && _appActive) {
      _finishChapterPreview();
      _cancelVideoOpen();
      _stopAutoTurn();
      _settleReadTime();
      _sessionActive = false;
      _appActive = false;
      unawaited(_persistProgress(lifecycleFlush: true));
    } else if (resumed && !_appActive) {
      _appActive = true;
      if (!_loading && _content.isNotEmpty) {
        _readStart = DateTime.now();
        _sessionActive = true;
        if (_chapterContent.needsRefresh()) {
          unawaited(_refreshCachedChapter(_chapter));
        }
      }
    }
    // Android's immersive confirmation takes focus (inactive), but the reader
    // is still visible. Suspending here restores the bars, dismisses that
    // confirmation mid-gesture, then recreates it when focus returns.
    if (!resumed && state != AppLifecycleState.inactive && _deviceActive) {
      _deviceActive = false;
      ++_deviceGeneration;
      debugPrint('[reader-system-bars] suspend: reader hidden');
      unawaited(_device.suspend());
    } else if (resumed && !_deviceActive) {
      _deviceActive = true;
      _syncOrientation();
      // Actual backgrounding may restore Android's bars. Reacquire once;
      // temporary system-window focus loss must not resend immersive mode.
      _syncSystemBars(force: true);
    }
    // Status broadcasts can arrive while inactive, and Android's brightness
    // slider lives in the notification shade. Refresh that snapshot on focus
    // return without releasing/reacquiring the system bars.
    if (focusRegained) unawaited(_refreshDevice());
    // 前台/后台切换不影响原生层音量键拦截（在 Activity 层，与 Flutter 生命周期
    // 无关），故此处无需重挂监听；仅同步一次状态即可。
    _followPoll.sync();
    _syncVolumeKeyEnabled();
    _syncEinkRefreshMode();
  }

  void _onEinkModeChanged() {
    if (!mounted) return;
    _syncEinkRefreshMode();
    setState(() {});
  }

  /// 软件白闪：盖一张全屏白帧 150ms 再撤掉。白帧本身就是一次可见闪烁，
  /// 墨水屏上这正是全刷的观感；连续请求进来时重计时，不叠加多闪。
  void _onEinkFlashRequest() {
    if (!mounted || !_einkEpdActive || !einkModeNotifier.value) return;
    _einkFlashTimer?.cancel();
    if (!_einkFlashVisible) setState(() => _einkFlashVisible = true);
    _einkFlashTimer = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      setState(() => _einkFlashVisible = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_sourceChapters.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: _errorView(),
      );
    }
    final reader = MediaQuery(
      data: readerMediaQueryWithCutoutInsets(
        StableSystemInsetsScope.rawMediaQueryOf(context),
      ),
      child: Builder(builder: _buildReader),
    );
    return DisplaySafeBackground(
      color: _effectivePreset.backgroundColor,
      child: reader,
    );
  }
}
