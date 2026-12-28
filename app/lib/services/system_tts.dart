import 'platform_channel.dart';
import 'platform_capabilities.dart';
import 'desktop_platform.dart';
import 'desktop_listening_volume.dart';
import 'linux_platform.dart';

import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show Float32List;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/media_item.dart';
import '../models/text_replacement_rule.dart';
import 'text_replacement_engine.dart';
import 'text_replacement_store.dart';
import 'api_client.dart';
import 'audio_playback_choice.dart';
import 'audio_preferences.dart';
import 'backend_transport.dart';
import 'chapter_cache_store.dart';
import 'chapter_text_formatter.dart';
import 'listening_session.dart';
import 'narration_sentence.dart';
import 'native_player.dart';
import 'ios_audio_session.dart';
import 'reader_style_store.dart';
import 'reader_chapter_order.dart';
import 'reader_history.dart';
import 'shuqi_reader_source.dart';
import 'library_store.dart';
import 'legado_http_tts_rule.dart';
import 'legado_http_tts_synthesizer.dart';

class SystemTtsEngine {
  const SystemTtsEngine(this.package, this.label);
  final String package;
  final String label;
}

class SystemTtsVoice {
  const SystemTtsVoice({
    required this.name,
    required this.locale,
    required this.label,
    this.network = false,
    this.quality = 300,
  });

  final String name;
  final String locale;
  final String label;
  final bool network;
  final int quality;

  bool get isChinese {
    final lower = locale.toLowerCase();
    return lower.startsWith('zh') ||
        lower.startsWith('cmn') ||
        lower.startsWith('yue') ||
        lower.contains('hans') ||
        lower.contains('hant') ||
        lower.endsWith('-cn') ||
        lower.endsWith('_cn') ||
        lower.endsWith('-tw') ||
        lower.endsWith('-hk');
  }

  String get displayLabel {
    final base = label.trim().isNotEmpty ? label.trim() : name;
    return network ? '$base · 在线' : base;
  }

  static List<SystemTtsVoice> sortVoices(Iterable<SystemTtsVoice> voices) {
    final list = voices.toList();
    list.sort((a, b) {
      if (a.isChinese != b.isChinese) return a.isChinese ? -1 : 1;
      if (a.network != b.network) return a.network ? 1 : -1;
      if (a.quality != b.quality) return b.quality.compareTo(a.quality);
      return a.displayLabel.compareTo(b.displayLabel);
    });
    return List.unmodifiable(list);
  }
}

class SystemTts {
  static const _channel = AppMethodChannel('fqapp/system_tts');
  static const _events = AppEventChannel('fqapp/system_tts_events');
  static final events = _events.receiveBroadcastStream();

  static Future<T?> _call<T>(String method, [Object? arguments]) async {
    requireSystemTtsSupport();
    final pending = _channel.invokeMethod<T>(method, arguments);
    // Linux worker owns the operation until acknowledgement, including close.
    return isLinuxDesktop
        ? pending
        : pending.timeout(const Duration(seconds: 20));
  }

  static Future<({List<SystemTtsEngine> engines, String? defaultEngine})>
  engines() async {
    final data = await _call<Map<Object?, Object?>>('engines');
    return (
      engines: [
        for (final item in (data?['engines'] as List? ?? const []))
          if (item is Map)
            SystemTtsEngine(item['package'] as String, item['label'] as String),
      ],
      defaultEngine: data?['defaultEngine'] as String?,
    );
  }

  static Future<List<SystemTtsVoice>> voices({String? engine}) async {
    try {
      final raw = await _call<List<Object?>>('voices', {
        if (engine != null && engine.isNotEmpty) 'engine': engine,
      });
      final parsed = <SystemTtsVoice>[];
      final seen = <String>{};
      for (final item in raw ?? const []) {
        if (item is! Map) continue;
        final name = item['name']?.toString() ?? '';
        if (name.isEmpty || !seen.add(name)) continue;
        final locale = item['locale']?.toString() ?? '';
        final label = item['label']?.toString() ?? name;
        final network = item['network'] == true;
        final quality = item['quality'] is num
            ? (item['quality'] as num).toInt()
            : 300;
        parsed.add(
          SystemTtsVoice(
            name: name,
            locale: locale,
            label: label,
            network: network,
            quality: quality,
          ),
        );
      }
      return SystemTtsVoice.sortVoices(parsed);
    } on MissingPluginException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static Future<int> initialize(SystemTtsPreferences prefs) async =>
      await _call<int>('initialize', {
        'engine': prefs.engine,
        'rate': prefs.rate,
        'pitch': prefs.safePitch,
        if (prefs.voice != null && prefs.voice!.isNotEmpty)
          'voice': prefs.voice,
        if (isLinuxDesktop && prefs.volume != null) 'volume': prefs.safeVolume,
      }) ??
      4000;

  /// Speaks [text] as utterance [id]. [queue] appends it behind the utterance
  /// already playing instead of cutting it off, which is what lets one sentence
  /// follow the previous one without a gap.
  static Future<void> speak(String text, String id, {bool queue = false}) =>
      _call<void>('speak', {'text': text, 'id': id, 'queue': queue});
  static Future<void> setVolume(double value) =>
      _call<void>('setVolume', {'volume': value});
  static Future<void> stop() => _call<void>('stop');

  /// Uses the same live rate control as the system media session.
  static Future<void> setRate(double rate) =>
      _call<void>('setRate', {'rate': rate.clamp(0.5, 3.0).toDouble()});

  static Future<void> setPitch(double pitch) =>
      _call<void>('setPitch', {'pitch': pitch.clamp(0.5, 2.0).toDouble()});

  static Future<void> setVoice(String? voice) =>
      _call<void>('setVoice', {'voice': voice});

  static Future<void> preview({
    required SystemTtsPreferences prefs,
    String text = '这是一段系统朗读试听，当前语速与音调已生效。',
  }) => _call<void>('preview', {
    'text': text,
    'engine': prefs.engine,
    'rate': prefs.rate,
    'pitch': prefs.safePitch,
    if (prefs.voice != null && prefs.voice!.isNotEmpty) 'voice': prefs.voice,
  });

  /// Stops the engine but **keeps** the audio focus: a pause must not abandon
  /// the focus, or the system never sends the GAIN that follows a call, and
  /// `focus_resume` can never bring the narration back.
  static Future<void> pause() => _call<void>('pause');
  static Future<void> shutdown() => _call<void>('shutdown');
  static Future<void> openSettings() => _call<void>('settings');

  static String errorMessage(Object error) => switch (error) {
    PlatformException(:final message) => message ?? '系统朗读失败，请检查引擎配置',
    MissingPluginException() => '当前平台不支持系统朗读',
    TimeoutException() => '朗读响应超时，请重试或更换引擎',
    StateError(:final message) => message,
    _ => '无法加载正文或朗读引擎，请重试',
  };
}

const Object _ttsPrefSentinel = Object();

class SystemTtsPreferences {
  const SystemTtsPreferences({
    this.engine,
    this.rate = 1,
    this.pitch = 1,
    this.voice,
    this.volume,
  });

  final String? engine;
  final double rate;
  final double pitch;
  final String? voice;

  /// 0..1 maps to libspeechd -100..100; null preserves the daemon default.
  final double? volume;

  double get safeRate => rate.isFinite ? rate.clamp(0.5, 3.0).toDouble() : 1.0;
  double get safePitch =>
      pitch.isFinite ? pitch.clamp(0.5, 2.0).toDouble() : 1.0;
  double get safeVolume =>
      volume?.isFinite == true ? volume!.clamp(0, 1).toDouble() : 1.0;

  SystemTtsPreferences copyWith({
    Object? engine = _ttsPrefSentinel,
    double? rate,
    double? pitch,
    Object? voice = _ttsPrefSentinel,
    Object? volume = _ttsPrefSentinel,
  }) => SystemTtsPreferences(
    engine: identical(engine, _ttsPrefSentinel)
        ? this.engine
        : engine as String?,
    rate: rate ?? this.rate,
    pitch: pitch ?? this.pitch,
    voice: identical(voice, _ttsPrefSentinel) ? this.voice : voice as String?,
    volume: identical(volume, _ttsPrefSentinel)
        ? this.volume
        : volume as double?,
  );

  static Future<SystemTtsPreferences> load() async {
    final sp = await SharedPreferences.getInstance();
    final rate = sp.getDouble('system_tts_rate') ?? 1.0;
    final pitch = sp.getDouble('system_tts_pitch') ?? 1.0;
    final voice = sp.getString('system_tts_voice');
    return SystemTtsPreferences(
      engine: sp.getString('system_tts_engine'),
      voice: voice != null && voice.isNotEmpty ? voice : null,
      volume: sp.containsKey('system_tts_volume')
          ? SystemTtsPreferences(
              volume: sp.getDouble('system_tts_volume'),
            ).safeVolume
          : null,
      rate: rate.isFinite ? rate.clamp(0.5, 3.0).toDouble() : 1.0,
      pitch: pitch.isFinite ? pitch.clamp(0.5, 2.0).toDouble() : 1.0,
    );
  }

  Future<void> save() async {
    final sp = await SharedPreferences.getInstance();
    if (engine == null || engine!.isEmpty) {
      await sp.remove('system_tts_engine');
    } else {
      await sp.setString('system_tts_engine', engine!);
    }
    if (voice == null || voice!.isEmpty) {
      await sp.remove('system_tts_voice');
    } else {
      await sp.setString('system_tts_voice', voice!);
    }
    await sp.setDouble('system_tts_rate', safeRate);
    await sp.setDouble('system_tts_pitch', safePitch);
    if (volume != null) await sp.setDouble('system_tts_volume', safeVolume);
  }
}

/// Builds the text the client TTS engines speak for one chapter: the chapter
/// title first, then the body paragraphs joined by '\n'.
///
/// The body has already had a leading title paragraph stripped by
/// [ChapterContent.withoutLeadingTitle], so a title that still matches the
/// first transformed body paragraph is not repeated (that paragraph is the
/// title the listener would hear anyway). A blank title contributes nothing.
/// [titleLength] is the length of the spoken title prefix inside [text] (0
/// when no separate title precedes the body); the character right after it is
/// the '\n' separator when a body follows.
({String text, int titleLength}) systemTtsSpokenText(
  String chapterTitle,
  List<ChapterBlock> bodyBlocks,
) {
  final paragraphs = bodyBlocks
      .whereType<ChapterParagraph>()
      .map((p) => p.text)
      .toList();
  final body = paragraphs.join('\n');
  final title = chapterTitle.trim();
  if (title.isEmpty) return (text: body, titleLength: 0);
  final firstBody = paragraphs
      .map((text) => text.trim())
      .firstWhere((text) => text.isNotEmpty, orElse: () => '');
  if (firstBody.isNotEmpty &&
      _withoutWhitespace(firstBody) == _withoutWhitespace(title)) {
    return (text: body, titleLength: 0);
  }
  return (
    text: body.isEmpty ? title : '$title\n$body',
    titleLength: title.length,
  );
}

String _withoutWhitespace(String value) => value.replaceAll(RegExp(r'\s+'), '');

/// Length of the title prefix (the spoken title plus its '\n' separator)
/// that precedes the body in [systemTtsSpokenText] output, or 0 when the
/// body starts at offset 0.
int systemTtsTitlePrefixLength(
  String chapterTitle,
  List<ChapterBlock> bodyBlocks,
) {
  final spoken = systemTtsSpokenText(chapterTitle, bodyBlocks);
  if (spoken.titleLength <= 0) return 0;
  return spoken.text.length > spoken.titleLength ? spoken.titleLength + 1 : 0;
}

/// All sources are data/store references. No reader State or BuildContext is
/// retained when loading the following chapter after the reader has closed.
class SystemTtsBook {
  SystemTtsBook({
    required this.bookId,
    required this.title,
    this.coverUrl = '',
    required List<Chapter> chapters,
    required this.startIndex,
    required this.initialContent,
    this.startOffset = 0,
    this.localOnly = false,
    this.textLoader,
    this.cache,
    TextReplacementSnapshot? replacementSnapshot,
    TextReplacementStore? replacementStore,
    this.replacementContext,
    this.displayResolver,
    this.historyStore,
  }) : replacementStore = replacementStore ?? TextReplacementStore.instance,
       replacementSnapshot =
           replacementSnapshot ??
           (replacementStore ?? TextReplacementStore.instance).snapshot,
       chapters = List.unmodifiable(chapters);

  final String bookId;
  final String title;

  /// 当前书的封面地址：交给 `ListenKeepAliveService` 当通知大图与媒体卡封面，
  /// 与听书走同一条通路（官方 `dn2/i.java` 的 `setLargeIcon`）。空串时退回
  /// 应用图标。
  final String coverUrl;

  final List<Chapter> chapters;
  final int startIndex;
  final ChapterContent initialContent;
  final int startOffset;
  final bool localOnly;
  final Future<String> Function(Chapter)? textLoader;
  final ChapterCache? cache;
  final ReaderStore? historyStore;

  String get initialChapterId => chapters[startIndex].itemId;
  final TextReplacementSnapshot replacementSnapshot;
  final TextReplacementStore replacementStore;
  final TextReplacementContext? replacementContext;

  /// Optional final-display resolver shared with the reader. When present it
  /// must return a result whose `source` is [content] (the immutable original)
  /// and whose `content` is the AI/custom display text.
  final Future<TextReplacementResult> Function(
    ChapterContent content,
    Chapter chapter,
  )?
  displayResolver;

  Future<TextReplacementResult> loadDisplay(
    int index, {
    BackendRequest? request,
    TextReplacementCancellation? cancellation,
  }) async {
    final content = await load(index, request: request);
    final resolver = displayResolver;
    if (resolver != null) return resolver(content, chapters[index]);
    return TextReplacementEngine.instance.transform(
      source: content,
      chapterTitle: chapters[index].title,
      snapshot: replacementSnapshot,
      cancellation: cancellation,
      context:
          replacementContext ??
          TextReplacementContext(bookId: bookId, bookTitle: title),
      target: TextReplacementTarget.tts,
      includeTitle: false,
    );
  }

  Future<ChapterContent> load(int index, {BackendRequest? request}) async {
    final chapter = chapters[index];
    // The reader loads the style store before creating this book. Narration
    // only reads its edits, including after the reader page has closed.
    final styles = ReaderStyleStore.instance;
    final edited = styles.chapterContentEdit(bookId, chapter.itemId);
    if (edited != null) return ChapterContent.fromCacheText(edited);
    if (chapter.itemId == initialChapterId) return initialContent;
    final loader = textLoader;
    // Imported files use the loader directly. Shuqi can also have pinned
    // chapters on disk, including chapters beyond the initial TTS page.
    if (localOnly && shuqiBookIdFromReaderId(bookId) == null) {
      if (loader == null) throw StateError('本地书籍正文不可用');
      return ChapterContent.fromCacheText(await loader(chapter));
    }
    try {
      final cached = await (cache ?? ChapterCacheStore.instance).read(
        bookId: bookId,
        chapterId: chapter.itemId,
      );
      if (cached != null) {
        final content = ChapterContent.fromCacheText(cached);
        if (!content.withoutLeadingTitle(chapter.title).isEmpty) return content;
      }
    } catch (_) {
      // Online novels retain their normal network fallback on a cache miss.
    }
    if (loader != null) {
      return ChapterContent.fromCacheText(await loader(chapter));
    }
    if (localOnly) throw StateError('本地书籍正文不可用');
    if (request?.isCancelled ?? false) throw BackendRequestAborted('已停止朗读');
    return ApiClient.instance.withCancellation(
      request ?? BackendRequest(),
      () => ApiClient.instance.chapterContent(chapter.itemId),
    );
  }

  static String plainText(ChapterContent content, String title) =>
      systemTtsSpokenText(
        title,
        content.withoutLeadingTitle(title).blocks,
      ).text;
}

// Note: .agents/notes/implemented/feature/2026-10-15-system-tts.md
// The scope serializes ownership. Generations cancel deferred loads/play, and
// utterance IDs reject late callbacks after pause, chapter changes or shutdown.
class SystemTtsPlayback extends ChangeNotifier with WidgetsBindingObserver {
  SystemTtsPlayback(
    this.book, {
    required this.beforePlay,
    required this.onStop,
    this.httpRule,
    LegadoHttpTtsSynthesizer? httpSynthesizer,
    NativePlayer Function()? httpPlayerFactory,
  }) : _httpSynthesizer = httpSynthesizer ?? LegadoHttpTtsSynthesizer(),
       _httpPlayerFactory =
           httpPlayerFactory ?? (() => NativePlayer(audioOnly: true)),
       index = book.startIndex,
       _chapters = book.chapters,
       _history = ReaderHistory(book.historyStore ?? LibraryStore.instance);

  final SystemTtsBook book;
  List<Chapter> _chapters;
  List<Chapter> get chapters => _chapters;
  int get canonicalIndex => _chapters.isEmpty || book.chapters.isEmpty
      ? 0
      : ReaderChapterOrder.instance.indexOfChapter(
          book.chapters,
          chapter.itemId,
        );
  final ReaderHistory _history;
  Future<void> _historyWrites = Future<void>.value();
  VoidCallback? _unsubscribeOrder;
  Timer? _historyTimer;
  TextReplacementResult? _displayContent;
  final Future<void> Function() beforePlay;
  final VoidCallback onStop;
  final LegadoHttpTtsRule? httpRule;
  final LegadoHttpTtsSynthesizer _httpSynthesizer;
  final NativePlayer Function() _httpPlayerFactory;
  int index;
  bool loading = false;
  bool wantPlay = false;
  // 上次暂停是被系统临时抢焦点（来电、导航）造成的：焦点交还时收到
  // focus_resume 就自动续播。用户手动暂停会清掉它，电话里自己停下的
  // 不会被误恢复。
  bool _resumeOnFocusGain = false;
  int? _visibilityResumeGeneration;
  Future<void> _visibilityPause = Future<void>.value();
  // 焦点已交还（收到 focus_resume），但当时 app 还在后台、不允许出声：
  // 记下来等回到前台再补。否则 resume() 的 _allowed 闸会把它直接吞掉。
  bool _pendingFocusResume = false;
  bool closed = false;
  bool completed = false;
  String? error;
  String? _engine;
  String? _voice;
  double _rate = 1.0;
  double _pitch = 1.0;
  DateTime? _sleepDeadline;
  Timer? _sleepTimer;
  Timer? _sleepTicker;
  SleepTimerChoice _sleepChoice = const SleepTimerChoice.off();

  double get rate => _rate;
  double get pitch => _pitch;
  String? get voice => _voice;
  String? get engine => _engine;
  bool get sleepAtChapterEnd => _sleepChoice.endOfChapter;
  bool get isHttpTts => httpRule != null;
  NativePlayer? get httpPlayer => _httpPlayer;

  int _volumeRevision = 0;

  Future<void> applyListeningVolume() async {
    if (!isMediaDesktop || closed) return;
    if (isHttpTts) {
      final player = _httpPlayer;
      await DesktopListeningVolume.apply(player);
      if (isLinuxDesktop && player != null && identical(player, _httpPlayer)) {
        _publish();
      }
      return;
    }
    if (!_ready) return;
    final revision = ++_volumeRevision;
    // AVSpeechUtterance snapshots volume at creation. Coalesce slider motion,
    // but stop a loud utterance immediately when the user mutes.
    if (isMacOSDesktop &&
        _queued.isNotEmpty &&
        DesktopListeningVolume.level.value > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (closed || !_ready || revision != _volumeRevision) return;
    }
    final restart =
        isMacOSDesktop &&
        !loading &&
        _current(_generation) &&
        _queued.isNotEmpty;
    final token = restart ? ++_generation : _generation;
    if (restart) {
      _resetQueue(_offset);
    }
    try {
      await _engineCall<void>(() async {
        if (closed || !_ready) return;
        if (restart && _current(token)) await SystemTts.stop();
        if (!closed && _ready) {
          await SystemTts.setVolume(DesktopListeningVolume.level.value);
        }
      });
      if (restart && _current(token)) {
        _schedulePump(token);
        await _pumps;
      } else if (isLinuxDesktop && revision == _volumeRevision) {
        _publish();
      }
    } catch (error) {
      if (restart && _current(token)) await _fail(error);
    }
  }

  Duration? get sleepRemaining {
    final deadline = _sleepDeadline;
    if (deadline == null) return null;
    final diff = deadline.difference(DateTime.now());
    return diff.isNegative ? Duration.zero : diff;
  }

  bool get hasSleepTimer => !_sleepChoice.isOff;
  SleepTimerChoice get sleepChoice => _sleepChoice;

  /// System and HTTP TTS share this session-local timer.
  void setSleepTimer(SleepTimerChoice choice) {
    if (closed) return;
    _cancelSleepTimers();
    _sleepChoice = choice;
    _sleepDeadline = null;
    if (choice.minutes case final minutes?) {
      final duration = Duration(minutes: minutes);
      _sleepDeadline = DateTime.now().add(duration);
      void expire() {
        if (closed) return;
        cancelSleepTimer();
        unawaited(pause());
      }

      _sleepTimer = Timer(duration, expire);
      _sleepTicker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (sleepRemaining == Duration.zero) {
          expire();
        } else {
          notifyListeners();
        }
      });
    }
    notifyListeners();
  }

  void cancelSleepTimer() => setSleepTimer(const SleepTimerChoice.off());

  void _cancelSleepTimers() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTicker?.cancel();
    _sleepTicker = null;
  }

  /// Persists and applies a new speech rate live during active narration.
  Future<void> setLiveRate(double nextRate) async {
    final clamped = nextRate.isFinite
        ? nextRate.clamp(0.5, 3.0).toDouble()
        : 1.0;
    final current = await SystemTtsPreferences.load();
    final updated = current.copyWith(rate: clamped);
    await updated.save();
    await applyPreferences(updated);
  }

  /// Persists and applies a new pitch live during active narration.
  Future<void> setLivePitch(double nextPitch) async {
    if (isHttpTts) return;
    final clamped = nextPitch.isFinite
        ? nextPitch.clamp(0.5, 2.0).toDouble()
        : 1.0;
    final current = await SystemTtsPreferences.load();
    final updated = current.copyWith(pitch: clamped);
    await updated.save();
    await applyPreferences(updated);
  }

  /// Persists and applies a new voice live during active narration.
  Future<void> setLiveVoice(String? nextVoice) async {
    if (isHttpTts) return;
    final normalized = nextVoice != null && nextVoice.trim().isNotEmpty
        ? nextVoice.trim()
        : null;
    final current = await SystemTtsPreferences.load();
    final updated = current.copyWith(voice: normalized);
    await updated.save();
    await applyPreferences(updated);
  }

  /// Applies updated [SystemTtsPreferences] to this live playback session.
  ///
  /// When playing, flushes the queued utterances and seamlessly restarts from
  /// the current sentence offset (`QUEUE_FLUSH`) so rate/pitch/voice changes
  /// take effect immediately without losing position or dropping audio focus.
  Future<void> applyPreferences(SystemTtsPreferences next) async {
    if (closed) return;
    final rateChanged = (_rate - next.safeRate).abs() > 0.001;
    final pitchChanged = (_pitch - next.safePitch).abs() > 0.001;
    final voiceChanged = _voice != next.voice;
    final engineChanged = _engine != next.engine;

    _rate = next.safeRate;
    _pitch = next.safePitch;
    _voice = next.voice;
    _engine = next.engine;
    notifyListeners();

    if (isHttpTts) {
      final player = _httpPlayer;
      if (player != null && rateChanged) {
        try {
          await player.setRate(_rate);
        } catch (error) {
          if (!closed) await _fail(_httpDecodeError(error));
          return;
        }
      }
      _publish();
      return;
    }

    if (!_ready) return;

    if (engineChanged) {
      _ready = false;
      if (wantPlay && !loading) {
        final token = ++_generation;
        final restartOffset = _rangeSeen ? _offset : _pieceStart;
        _offset = _safeOffset(restartOffset.clamp(0, _text.length));
        _resetQueue(_offset);
        try {
          await _begin(token);
        } catch (e) {
          if (!closed && token == _generation) await _fail(e);
        }
      }
      return;
    }

    if (!rateChanged && !pitchChanged && !voiceChanged) return;

    await _engineCall<void>(() async {
      if (rateChanged) {
        try {
          await SystemTts.setRate(_rate);
        } on MissingPluginException {
          // Allow lightweight platform mocks without setRate.
        }
      }
      if (pitchChanged) {
        try {
          await SystemTts.setPitch(_pitch);
        } on MissingPluginException {
          // Allow lightweight platform mocks without setPitch.
        }
      }
      if (voiceChanged) {
        try {
          await SystemTts.setVoice(_voice);
        } on MissingPluginException {
          // Allow lightweight platform mocks without setVoice.
        }
      }
    });

    if (closed) return;
    if (wantPlay && !loading && _text.isNotEmpty) {
      final token = ++_generation;
      final restartOffset = _rangeSeen ? _offset : _pieceStart;
      _offset = _safeOffset(restartOffset.clamp(0, _text.length));
      _resetQueue(_offset);
      _schedulePump(token);
      await _pumps;
    } else {
      _publish();
    }
  }

  String _text = '';
  int _estimatedDurationMs = 0;

  // The Android media clock runs at _rate. Keep its 1x length stable across
  // speed changes and map both directions using the reader's UTF-16 offsets.
  static int _estimateSpeechMs(String text) {
    var ms = 0;
    final units = RegExp(r'[A-Za-z]+|[^\s]', unicode: true);
    for (final match in units.allMatches(text)) {
      final first = text.codeUnitAt(match.start);
      final latin =
          (first >= 65 && first <= 90) || (first >= 97 && first <= 122);
      ms += latin ? 400 : 220;
    }
    return ms < 1000 ? 1000 : ms;
  }

  /// Length of the spoken chapter-title prefix at the start of [_text], or 0
  /// when the chapter has no title (or it is already the first body text).
  int _spokenTitleLength = 0;
  int _offset = 0;
  int _pieceStart = 0;
  int _pieceEnd = 0;
  int _generation = 0;
  int _serial = 0;
  int _maxLength = 300;

  /// Utterances already handed to the engine, keyed by utterance id. One
  /// sentence each: most Chinese voices never report progress inside an
  /// utterance, so the sentence is the finest wash the reader can get.
  final Map<String, ({int start, int end})> _queued = {};

  /// Id of the utterance the engine has started. Events from utterances still
  /// waiting in its queue must not move the highlight.
  String? _speakingId;

  /// First character not yet handed to the engine.
  int _cursor = 0;

  /// The next `speak` must replace the engine queue instead of appending.
  bool _flushing = true;
  bool _ready = false;
  bool _started = false;

  /// Whether the current piece has reported an `onRangeStart`. This no longer
  /// decides the wash — a piece is one sentence — but it keeps [_offset]
  /// tracking the voice inside a long sentence, so progress and the follow
  /// page do not lag behind by a whole sentence.
  bool _rangeSeen = false;
  bool _rangeCapable = false;
  bool _appActive = true;
  StreamSubscription<dynamic>? _subscription;
  NativePlayer? _httpPlayer;
  File? _httpFile;
  StreamSubscription<bool>? _httpCompleteSubscription;
  StreamSubscription<Duration>? _httpPositionSubscription;
  StreamSubscription<Object>? _httpErrorSubscription;
  BackendRequest? _httpRequest;
  int _httpPlayerGeneration = 0;
  Future<void> _notificationQueue = Future<void>.value();
  Timer? _progressNotification;
  int? _publishedPercent;
  int? _publishedBucketSeconds;
  late final _androidRate = Float32List(1);
  Future<void> _pumps = Future<void>.value();
  Future<void> _engineQueue = Future<void>.value();
  Future<void>? _closeFuture;
  BackendRequest? _loadRequest;
  TextReplacementCancellation? _replacementCancellation;

  Chapter get chapter => _chapters[index];
  double get progress =>
      _text.isEmpty ? 0 : (_offset / _text.length).clamp(0, 1);
  bool get _allowed =>
      !(isLinuxDesktop && DesktopSystemSession.instance.suspended) &&
      (_appActive || AudioPreferences.instance.backgroundPlayback.value);

  final String _mediaOwner = NativePlayer.allocateRemoteOwner();

  void start() {
    if (_started || closed) return;
    _started = true;
    // Rule updates can occur while this book waits for history or ownership,
    // before this session has subscribed to future changes.
    if (book.replacementStore.snapshot.revision !=
        book.replacementSnapshot.revision) {
      _replacementChanged();
      return;
    }
    WidgetsBinding.instance.addObserver(this);
    if (isLinuxDesktop) {
      DesktopSystemSession.instance.addListener(_systemSessionChanged);
    }
    book.replacementStore.changes.addListener(_replacementChanged);
    _appActive =
        WidgetsBinding.instance.lifecycleState == null ||
        playbackAppIsActive(WidgetsBinding.instance.lifecycleState!);
    AudioPreferences.instance.backgroundPlayback.addListener(
      _preferencesChanged,
    );
    if (!isHttpTts) {
      _subscription = SystemTts.events.listen(
        _event,
        onError: (Object e) {
          if (!closed) unawaited(_fail(e));
        },
      );
    }
    NativePlayer.setRemoteCommandHandler(
      owner: _mediaOwner,
      onSetting: (property, value) async {
        if (closed) throw StateError('Closed TTS');
        if (isHttpTts) {
          final player = _httpPlayer;
          if (player == null) throw StateError('HTTP 朗读播放器尚未就绪');
          if (property == 'Volume') {
            await player.setVolume(value);
            if (isMediaDesktop && !closed && identical(player, _httpPlayer)) {
              DesktopListeningVolume.select(value);
            }
            return value;
          }
          await player.setRate(value);
          return value;
        }
        await SystemTts._call<void>(
          property == 'Volume' ? 'setVolume' : 'setRate',
          {property == 'Volume' ? 'volume' : 'rate': value},
        );
        if (closed) throw StateError('Closed TTS');
        final settings = await SystemTts._call<Map>('getPlaybackSettings');
        final actual =
            (settings![property == 'Volume' ? 'volume' : 'rate'] as num)
                .toDouble();
        if (isMediaDesktop && property == 'Volume' && !closed) {
          DesktopListeningVolume.select(actual);
        }
        return actual;
      },
      onAction: (action) {
        if (closed) return;
        switch (action) {
          case 'interruptionPause':
            unawaited(_pauseForInterruption());
          case 'interruptionResume':
            if (_resumeOnFocusGain) {
              if (_allowed) {
                unawaited(resume());
              } else {
                _pendingFocusResume = true;
              }
            }
          case 'play':
            unawaited(resume());
          case 'pause':
            unawaited(pause());
          case 'playPause':
            unawaited(toggle());
          case 'prev':
            unawaited(openChapter(index - 1));
          case 'next':
            unawaited(openChapter(index + 1));
          case 'stop':
            onStop();
        }
      },
      onSeek: isHttpTts
          ? (milliseconds) => unawaited(_httpSeek(milliseconds))
          : isAndroidPlatform
          ? _seekSpeech
          : null,
    );
    unawaited(_startOrdered());
  }

  Future<void> _startOrdered() async {
    try {
      await ReaderChapterOrder.instance.load();
      if (closed) return;
      final chapterId = chapter.itemId;
      _chapters = ReaderChapterOrder.instance.chapters(
        book.bookId,
        book.chapters,
      );
      index = ReaderChapterOrder.instance.indexOfChapter(
        _chapters,
        chapterId,
        fallback: index,
      );
      _unsubscribeOrder = ReaderChapterOrder.instance.subscribe(
        book.bookId,
        _orderChanged,
      );
      _historyTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (wantPlay && !loading) unawaited(_persistProgress());
      });
      await openChapter(index, offset: book.startOffset);
    } catch (e) {
      if (!closed) await _fail(e);
    }
  }

  Future<void> _orderChanged() async {
    if (closed || _chapters.isEmpty) return;
    final chapterId = chapter.itemId;
    _chapters = ReaderChapterOrder.instance.chapters(
      book.bookId,
      book.chapters,
    );
    index = ReaderChapterOrder.instance.indexOfChapter(
      _chapters,
      chapterId,
      fallback: index,
    );
    // The engine only queues sentences from this identity. Remapping its
    // index leaves the spoken character and queued sentences untouched.
    _publish();
    await _persistProgress();
  }

  Future<void> openChapter(int next, {int offset = 0}) async {
    IosAudioSession.cancelInterruption(_mediaOwner);
    if (closed || next < 0 || next >= _chapters.length) return;
    final target = _chapters[next];
    unawaited(_persistProgress());
    final token = ++_generation;
    _estimatedDurationMs = 0;
    _loadRequest?.cancel();
    _replacementCancellation?.cancel();
    final cancellation = _replacementCancellation =
        TextReplacementCancellation();
    final request = _loadRequest = BackendRequest();
    _httpRequest?.cancel();
    _httpRequest = null;
    await _disposeHttpPlayer();
    _resetQueue(_offset);
    wantPlay = _allowed;
    loading = true;
    completed = false;
    error = null;
    index = next;
    _text = '';
    _spokenTitleLength = 0;
    _displayContent = null;
    // The old piece belongs to the previous chapter's coordinates; keeping it
    // would let the reader paint a range that now points into other text.
    _pieceStart = 0;
    _pieceEnd = 0;
    _offset = offset;
    _publish();
    try {
      if (!isHttpTts) await _engineCall<void>(() => SystemTts.stop());
      if (closed || token != _generation) return;
      final sourceIndex = book.chapters.indexWhere(
        (c) => c.itemId == target.itemId,
      );
      if (sourceIndex < 0) throw StateError('章节已不在目录中');
      final content = await book
          .loadDisplay(
            sourceIndex,
            request: request,
            cancellation: cancellation,
          )
          .timeout(
            const Duration(seconds: 30),
            onTimeout: () {
              request.cancel();
              throw TimeoutException('正文加载超时');
            },
          );
      if (closed || token != _generation) return;
      _displayContent = content;
      final spoken = systemTtsSpokenText(
        chapter.title,
        content.bodyBlocks(chapter.title),
      );
      _text = spoken.text;
      _spokenTitleLength = spoken.titleLength;
      if (_text.trim().isEmpty) throw StateError('本章没有可朗读的文字');
      if (isAndroidPlatform && !isHttpTts) {
        _estimatedDurationMs = _estimateSpeechMs(_text);
      }
      _offset = _safeOffset(_offset.clamp(0, _text.length));
      loading = false;
      unawaited(_persistProgress());
      if (wantPlay) {
        await _begin(token);
      } else {
        _publish();
      }
    } catch (e) {
      if (!closed && token == _generation) await _fail(e);
    } finally {
      if (identical(_loadRequest, request)) _loadRequest = null;
    }
  }

  Future<void> _begin(int token) async {
    // A seek during audio handoff or engine initialization changes the
    // starting offset. Only this generation may start speech once ready.
    if (isAndroidPlatform && !isHttpTts) loading = true;
    await beforePlay();
    if (!_current(token)) return;
    if (isMediaDesktop || isAndroidPlatform) {
      NativePlayer.claimRemoteOwner(_mediaOwner);
    }
    if (isIOSPlatform) {
      NativePlayer.claimRemoteOwner(_mediaOwner);
      if (!await IosAudioSession.prepare(owner: _mediaOwner, mode: 'audio')) {
        if (_current(token)) {
          wantPlay = false;
          loading = false;
          _publish();
        }
        return;
      }
      if (!_current(token)) return;
    }
    if (!_ready) {
      loading = true;
      _publish();
      final prefs = await SystemTtsPreferences.load();
      if (!_current(token)) return;
      _engine = isHttpTts ? 'http:${httpRule!.id}' : prefs.engine;
      _voice = isHttpTts ? null : prefs.voice;
      _rate = prefs.safeRate;
      _pitch = prefs.safePitch;
      // A pending pause/stop must land before a new engine starts, but the
      // initialization itself stays cancellable: pause() must not wait for a
      // slow engine handshake before it can invalidate this generation.
      await _engineQueue;
      if (!_current(token)) return;
      if (isHttpTts) {
        _maxLength = 300;
      } else {
        _maxLength = (await SystemTts.initialize(prefs)).clamp(2, 300);
        if (!_current(token)) return;
      }
      _ready = true;
      if (isMediaDesktop && !isHttpTts && DesktopListeningVolume.hasSelection) {
        await applyListeningVolume();
        if (!_current(token)) return;
      }
    }
    loading = false;
    _resetQueue(_offset);
    _schedulePump(token);
    await _pumps;
  }

  bool _current(int token) =>
      !closed && token == _generation && wantPlay && _allowed;

  bool get _canSeekSpeech =>
      !closed && _allowed && error == null && _estimatedDurationMs > 0;

  void _seekSpeech(int milliseconds) {
    // The previous chapter can still be on the platform while a notification
    // is in flight, even after the next chapter's text has loaded.
    if (!_canSeekSpeech ||
        !NativePlayer.ownsRemoteChapter(_mediaOwner, chapter.itemId)) {
      return;
    }
    // Leave a playable character at the end. A whitespace-only suffix never
    // produces an utterance, so there would be no completion callback.
    final last = _text.trimRight().length - 1;
    final target = (milliseconds / _estimatedDurationMs * _text.length).round();
    _offset = _safeOffset(target.clamp(0, last));
    _resetQueue(_offset);
    _rangeSeen = false;
    _pieceStart = _pieceEnd = _offset;
    completed = false;
    if (wantPlay && !loading) {
      // The first utterance flushes both the playing and queued sentences.
      _schedulePump(++_generation);
    } else {
      _publish(seeked: true);
    }
    unawaited(_persistProgress());
  }

  int _safeOffset(int offset) {
    if (offset > 0 && offset < _text.length) {
      final unit = _text.codeUnitAt(offset);
      if (unit >= 0xdc00 && unit <= 0xdfff) return offset - 1;
    }
    return offset;
  }

  /// Drops the engine side of the session and rewinds the enqueue cursor.
  void _resetQueue(int offset) {
    _queued.clear();
    _speakingId = null;
    _cursor = offset;
    _flushing = true;
  }

  /// Keeps the engine queue one sentence ahead of the voice.
  ///
  /// Speaking a sentence and waiting for `done` before the next one leaves an
  /// audible hole every few seconds, so the next utterance is appended while
  /// the current one plays. One ahead is enough to hide the start latency and
  /// still stops promptly.
  Future<void> _pump(int token) async {
    if (isHttpTts) {
      await _pumpHttp(token);
      return;
    }
    // Re-checked per sentence: a pause inside the loop must not enqueue more.
    // The macOS flutter_tts bridge has one callback ID and no per-sentence
    // start events. Keep its ID bound to the utterance actually playing.
    final queueDepth = isMacOSDesktop ? 1 : 2;
    while (_current(token) && _queued.length < queueDepth) {
      final range = nextSentenceRange(_text, _cursor, maxLength: _maxLength);
      if (range == null) return;
      _cursor = range.end;
      final id = '${identityHashCode(this)}-${++_serial}';
      _queued[id] = range;
      final flush = _flushing || isMacOSDesktop;
      if (flush) {
        _flushing = false;
        // The first utterance of a position is the one that will speak, so it
        // owns the reader from here on: some engines never fire `onStart`, and
        // their range callbacks would otherwise have no owner to attach to.
        _show(id, range);
        // Android 15+ requires foreground eligibility before requesting audio
        // focus.
        await _notificationQueue;
        if (!_current(token) || !_queued.containsKey(id)) return;
      }
      await _engineCall<void>(
        () => SystemTts.speak(
          _text.substring(range.start, range.end),
          id,
          queue: !flush,
        ),
      );
      if (!_current(token)) return;
    }
  }

  Future<void> _pumpHttp(int token) async {
    if (!_current(token) || _httpPlayer != null || _httpRequest != null) return;
    final range = nextSentenceRange(_text, _cursor, maxLength: _maxLength);
    if (range == null) return;
    _cursor = range.end;
    final id = '${identityHashCode(this)}-${++_serial}';
    _queued[id] = range;
    final request = _httpRequest = BackendRequest();
    loading = true;
    _show(id, range);
    try {
      final audio = await _httpSynthesizer.synthesize(
        rule: httpRule!,
        text: _text.substring(range.start, range.end),
        rate: _rate,
        cancellation: request,
      );
      if (!_current(token) || request.isCancelled) return;
      final extension = _audioExtension(audio.contentType, audio.bytes);
      if (extension == null) {
        throw const LegadoHttpTtsException(
          '收到的音频格式无法识别；请检查服务器音频编码和 Content-Type',
        );
      }
      final directory = await getTemporaryDirectory();
      if (!_current(token) || request.isCancelled) return;
      final file = File(
        '${directory.path}${Platform.pathSeparator}'
        'fq-http-tts-${identityHashCode(this)}-${++_httpPlayerGeneration}.$extension',
      );
      _httpFile = file;
      await file.writeAsBytes(audio.bytes, flush: true);
      if (!_current(token) || request.isCancelled) return;

      final player = _httpPlayerFactory()..iosMediaOwner = _mediaOwner;
      final generation = _httpPlayerGeneration;
      _httpPlayer = player;
      _httpCompleteSubscription = player.completedStream.listen((completed) {
        if (completed) {
          unawaited(_httpUtteranceDone(token, generation, id, player));
        }
      });
      _httpPositionSubscription = player.positionStream.listen((position) {
        if (_current(token) && generation == _httpPlayerGeneration) {
          _httpPositionChanged(position, player.duration);
        }
      });
      _httpErrorSubscription = player.errorStream.listen((error) {
        if (_current(token) && generation == _httpPlayerGeneration) {
          unawaited(_fail(_httpDecodeError(error)));
        }
      });
      await player.create(file.uri.toString(), '');
      if (!_current(token) || request.isCancelled) return;
      if (player.lastError case final Object error) {
        throw _httpDecodeError(error);
      }
      await player.setRate(_rate);
      if (!_current(token) || request.isCancelled) return;
      if (isMediaDesktop) {
        await DesktopListeningVolume.apply(player);
        if (!_current(token) || request.isCancelled) return;
      }
      await player.play();
      if (!_current(token) || request.isCancelled) return;
      loading = false;
      _publish();
    } catch (error) {
      if (!_current(token) || request.isCancelled) return;
      await _fail(error);
    } finally {
      if (identical(_httpRequest, request)) _httpRequest = null;
    }
  }

  void _httpPositionChanged(Duration position, Duration duration) {
    final id = _speakingId;
    final range = id == null ? null : _queued[id];
    if (range == null || duration <= Duration.zero) return;
    final fraction = (position.inMicroseconds / duration.inMicroseconds).clamp(
      0.0,
      1.0,
    );
    _offset = _safeOffset(
      range.start + ((range.end - range.start) * fraction).round(),
    );
    _publish(notification: false);
  }

  Future<void> _httpUtteranceDone(
    int token,
    int playerGeneration,
    String id,
    NativePlayer player,
  ) async {
    if (!_current(token) ||
        playerGeneration != _httpPlayerGeneration ||
        !identical(_httpPlayer, player)) {
      return;
    }
    final range = _queued.remove(id);
    if (range == null) return;
    await _disposeHttpPlayer();
    if (!_current(token)) return;
    _speakingId = null;
    _offset = range.end;
    _pieceStart = range.start;
    _pieceEnd = range.end;
    loading = false;
    if (nextSentenceRange(_text, _cursor, maxLength: _maxLength) == null) {
      await _advance(token);
      return;
    }
    // The next sentence publishes the new offset together with its loading state.
    _publish(notification: !isAndroidPlatform);
    _schedulePump(token);
  }

  Future<void> _httpSeek(int milliseconds) async {
    final player = _httpPlayer;
    if (player == null || milliseconds < 0) return;
    try {
      await player.seek(Duration(milliseconds: milliseconds));
      _httpPositionChanged(player.position, player.duration);
    } catch (error) {
      await _fail(_httpDecodeError(error));
    }
  }

  Future<void> _disposeHttpPlayer() async {
    ++_httpPlayerGeneration;
    final player = _httpPlayer;
    _httpPlayer = null;
    await _httpCompleteSubscription?.cancel();
    await _httpPositionSubscription?.cancel();
    await _httpErrorSubscription?.cancel();
    _httpCompleteSubscription = null;
    _httpPositionSubscription = null;
    _httpErrorSubscription = null;
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {
        // Teardown errors must not replace the user's playback error.
      }
    }
    final file = _httpFile;
    _httpFile = null;
    if (file != null) {
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // The OS may still own the decoder handle during teardown.
      }
    }
  }

  Object _httpDecodeError(Object error) {
    if (error is LegadoHttpTtsException) return error;
    if (error is NativePlaybackException && error.message.trim().isNotEmpty) {
      return LegadoHttpTtsException('本机无法解码或播放朗读音频：${error.message}');
    }
    return LegadoHttpTtsException(
      '本机无法打开朗读音频（${error.runtimeType}）；请检查音频格式和播放器权限',
      cause: error,
    );
  }

  String? _audioExtension(String contentType, List<int> bytes) {
    final mime = contentType.toLowerCase().split(';').first.trim();
    const extensions = {
      'audio/mpeg': 'mp3',
      'audio/mp3': 'mp3',
      'audio/wav': 'wav',
      'audio/x-wav': 'wav',
      'audio/ogg': 'ogg',
      'audio/opus': 'opus',
      'audio/flac': 'flac',
      'audio/aac': 'aac',
      'audio/mp4': 'm4a',
      'audio/x-m4a': 'm4a',
      'audio/webm': 'webm',
    };
    final known = extensions[mime];
    if (known != null) return known;
    bool ascii(int offset, String expected) =>
        bytes.length >= offset + expected.length &&
        String.fromCharCodes(bytes.skip(offset).take(expected.length)) ==
            expected;
    if (ascii(0, 'ID3') ||
        bytes.length > 1 && bytes[0] == 0xff && (bytes[1] & 0xe0) == 0xe0) {
      return 'mp3';
    }
    if (ascii(0, 'RIFF') && ascii(8, 'WAVE')) return 'wav';
    if (ascii(0, 'OggS')) return 'ogg';
    if (ascii(0, 'fLaC')) return 'flac';
    if (ascii(4, 'ftyp')) return 'm4a';
    return null;
  }

  /// Speak/pause/stop calls share one queue so a late pause/stop can never land
  /// after the next resume's speak and silence it.
  Future<T> _engineCall<T>(Future<T> Function() call) {
    final next = _engineQueue.then((_) => call());
    _engineQueue = next.then<void>((_) {}).catchError((Object _) {});
    return next;
  }

  /// Serializes [_pump]. Two overlapping runs would append a sentence behind
  /// the one a pending flush is about to replace: the engine drops it and the
  /// reader waits for a `done` that never comes.
  void _schedulePump(int token) {
    _pumps = _pumps.then((_) => _pump(token)).catchError((Object e) async {
      if (!closed && token == _generation) await _fail(e);
    });
  }

  /// Points the reader at [id] and publishes its sentence.
  void _show(String id, ({int start, int end}) range) {
    // The previous utterance's done event can already have advanced to this id.
    if (_speakingId == id) return;
    if (_rangeSeen) _rangeCapable = true;
    _rangeSeen = false;
    _speakingId = id;
    _pieceStart = range.start;
    _pieceEnd = range.end;
    _offset = range.start;
    _publish();
  }

  MapEntry<String, ({int start, int end})>? _earliest() {
    MapEntry<String, ({int start, int end})>? best;
    for (final entry in _queued.entries) {
      if (best == null || entry.value.start < best.value.start) best = entry;
    }
    return best;
  }

  Future<void> _advance(int token) async {
    if (!_current(token)) return;
    final last = index + 1 >= _chapters.length;
    final counting = _sleepChoice.chapters != null;
    _sleepChoice = _sleepChoice.afterChapter(isLast: last);
    if (last || (counting && _sleepChoice.isOff)) {
      // 记住句队列已耗尽，避免手动继续时在章末空转。
      completed = true;
      await pause();
      return;
    }
    await openChapter(index + 1);
  }

  void _event(dynamic value) {
    if (closed || value is! Map) return;
    if (value['type'] == 'interrupted') {
      // 旧事件没有 keepFocus 字段，按临时打断处理以兼容既有调用方。
      if (value['keepFocus'] == false) {
        unawaited(_stopForFocusLoss());
      } else {
        // 焦点被临时抢走（来电、导航提示）：停朗读但**不弃焦点**，等系统
        // 交还焦点时的 focus_resume 自动续播。带不带 id 都一样处理。
        unawaited(_pauseForInterruption());
      }
      return;
    }
    if (value['type'] == 'engine_stopped') {
      unawaited(_fail(StateError('朗读引擎已停止，请重试')));
      return;
    }
    if (value['type'] == 'focus_resume') {
      if (!_resumeOnFocusGain) return;
      if (_allowed) {
        _resumeOnFocusGain = false;
        unawaited(resume());
      } else {
        // 挂断那一下人还在通话界面或锁屏上：等回到前台再补。
        _pendingFocusResume = true;
      }
      return;
    }
    final id = value['id'];
    if (id is! String) return;
    final range = _queued[id];
    // A queued utterance that has not started yet, or a callback from the
    // piece that is already behind us: neither may move the reader.
    if (range == null && id != _speakingId) return;
    switch (value['type']) {
      case 'start':
        if (range != null) _show(id, range);
        _schedulePump(_generation);
      case 'range':
        final start = value['start'];
        if (range == null ||
            id != _speakingId ||
            start is! int ||
            start < 0 ||
            start >= range.end - range.start) {
          return;
        }
        _rangeSeen = true;
        _offset = _safeOffset(range.start + start);
        _publish(notification: false);
      case 'done':
        _queued.remove(id);
        if (_speakingId == id) _speakingId = null;
        if (range != null) _offset = range.end;
        // Engines that never call `onRangeStart` still fire `done`, so the
        // highlight is advanced here as well — the next sentence is already
        // playing by the time this lands.
        final next = _earliest();
        if (next != null) {
          _show(next.key, next.value);
        } else if (nextSentenceRange(_text, _cursor, maxLength: _maxLength) ==
            null) {
          final token = _generation;
          unawaited(_advance(token));
          return;
        }
        _schedulePump(_generation);
      case 'error':
        unawaited(_fail(StateError('引擎朗读失败，请检查音色或网络后重试')));
    }
  }

  Future<void> toggle() => wantPlay ? pause() : resume();

  Future<void> resume() async {
    IosAudioSession.cancelInterruption(_mediaOwner);
    if (closed || wantPlay || !_allowed) return;
    _pendingFocusResume = false;
    _resumeOnFocusGain = false;
    if (completed && index + 1 < _chapters.length) {
      await openChapter(index + 1);
      return;
    }
    if (_text.isEmpty) {
      await openChapter(index, offset: _offset);
      return;
    }
    final token = ++_generation;
    wantPlay = true;
    if (isLinuxDesktop || isIOSPlatform) {
      NativePlayer.claimRemoteOwner(_mediaOwner);
    }
    error = null;
    if (completed) {
      _offset = 0;
      completed = false;
    }
    try {
      await _begin(token);
    } catch (e) {
      if (!closed && token == _generation) await _fail(e);
    }
  }

  /// 用户主动暂停（阅读页胶囊、听书面板的暂停钮）。
  ///
  /// 和被打断不一样：用户按停之后可能去放音乐、打游戏，这时还占着音频焦点
  /// 会让蓝牙播放键、媒体通知都指向这个已经停下的朗读。所以这里照旧 `stop()`，
  /// 把焦点交还；`_pauseForInterruption` 才保留焦点等系统交还后自动续播。
  Future<void> pause() async {
    IosAudioSession.cancelInterruption(_mediaOwner);
    _visibilityResumeGeneration = null;
    if (closed) return;
    // 用户（或任何非焦点路径）主动暂停：清掉「挂断后自动续播」的意图，
    // 电话里自己按停的，挂断后不会被复活。
    _resumeOnFocusGain = false;
    _pendingFocusResume = false;
    await _halt(keepFocus: false);
    await _persistProgress();
  }

  /// 焦点被临时抢走（来电、导航提示）造成的暂停：记下打断前是否在播，
  /// 焦点交还（focus_resume）时据此续播。用户手动暂停会清掉这个意图。
  Future<void> _pauseForInterruption() async {
    if (closed || (!wantPlay && !loading)) return;
    if (wantPlay) _resumeOnFocusGain = true;
    await _halt(keepFocus: true);
  }

  /// 永久丢失焦点（其他应用接管媒体音频、拔耳机）后不能等 GAIN：旧焦点
  /// 已经交还，系统不会再发恢复事件。下次播放必须重新初始化引擎并重新
  /// 申请焦点，否则在线引擎可能继续“成功”朗读但实际没有输出。
  Future<void> _stopForFocusLoss() async {
    if (closed) return;
    _resumeOnFocusGain = false;
    _pendingFocusResume = false;
    _ready = false;
    await _halt(keepFocus: false);
  }

  /// [keepFocus] 为真时停朗读但**不放弃音频焦点**：一旦弃了，系统在对方
  /// 说完后就不会再发 GAIN，自动续播永远等不到。只有「被打断」这一种暂停
  /// 需要它；用户手动暂停与出错停下都交还焦点。
  Future<void> _halt({required bool keepFocus}) async {
    ++_generation;
    _loadRequest?.cancel();
    if (isHttpTts) {
      final player = _httpPlayer;
      final id = _speakingId;
      final range = id == null ? null : _queued[id];
      if (player != null && range != null && player.duration > Duration.zero) {
        final fraction =
            (player.position.inMicroseconds / player.duration.inMicroseconds)
                .clamp(0.0, 1.0);
        _offset = _safeOffset(
          range.start + ((range.end - range.start) * fraction).round(),
        );
      }
      _httpRequest?.cancel();
      _httpRequest = null;
    }
    _resetQueue(_offset);
    wantPlay = false;
    loading = false;
    _publish();
    if (isHttpTts) {
      await _disposeHttpPlayer();
    } else {
      try {
        await _engineCall<void>(
          () => keepFocus ? SystemTts.pause() : SystemTts.stop(),
        );
      } catch (_) {}
    }
  }

  Future<void> _fail(Object e) async {
    if (closed) return;
    error = e is LegadoHttpTtsException ? e.message : SystemTts.errorMessage(e);
    _ready = false;
    await pause();
  }

  ({int offset, int length})? _readingPosition() {
    final display = _displayContent;
    if (display == null || _text.isEmpty) return null;
    final source = display.source;
    final rawTitle = chapter.title;
    final hasTitle = _spokenTitleLength > 0;
    final body = source.withoutLeadingTitle(rawTitle);
    var sourceStart = rawTitle.isEmpty ? 0 : rawTitle.length + 1;
    var spokenStart = hasTitle
        ? (_text.length > _spokenTitleLength
              ? _spokenTitleLength + 1
              : _text.length)
        : 0;
    var sourceOffset = sourceStart;
    var found = false;
    if (hasTitle && _offset <= _spokenTitleLength) {
      sourceOffset = _offset >= _spokenTitleLength
          ? rawTitle.length
          : _offset.clamp(0, rawTitle.length);
      found = true;
    }
    var sourceCursor = 0;
    for (final block in body.blocks) {
      final sourceLength = block.readerText.length;
      if (block is ChapterParagraph) {
        while (sourceCursor < source.blocks.length &&
            !identical(source.blocks[sourceCursor], block)) {
          sourceCursor++;
        }
        final originalIndex = sourceCursor < source.blocks.length
            ? sourceCursor++
            : source.blocks.indexOf(block);
        if (originalIndex < 0 ||
            originalIndex >= display.content.blocks.length) {
          sourceStart += sourceLength + 1;
          continue;
        }
        final shown = display.content.blocks[originalIndex] as ChapterParagraph;
        final end = spokenStart + shown.text.length;
        if (!found && _offset <= end) {
          final local = (_offset - spokenStart).clamp(0, shown.text.length);
          sourceOffset =
              sourceStart +
              (display.paragraphMaps[originalIndex]?.toSource(
                    local,
                    bias: TextBoundaryBias.start,
                  ) ??
                  local);
          found = true;
        }
        spokenStart = end + 1;
      }
      sourceStart += sourceLength + 1;
    }
    final length = (sourceStart - 1).clamp(0, 0x7fffffff);
    return (
      offset: (found ? sourceOffset : length).clamp(0, length),
      length: length,
    );
  }

  Future<void> _persistProgress() {
    final position = _readingPosition();
    if (position == null || loading || _chapters.isEmpty) return _historyWrites;
    final snapshot = <String, dynamic>{
      'id': book.bookId,
      'bookId': book.bookId,
      'kind': 'book',
      'title': book.title,
      'cover': book.coverUrl,
      'chapterId': chapter.itemId,
      'episode': index,
      'chapterCount': _chapters.length,
      'positionVersion': 2,
      'textOffset': position.offset,
      'position': 0.0,
      'maxScroll': 0.0,
      'progress':
          (index +
              (position.length > 0 ? position.offset / position.length : 0)) /
          _chapters.length,
      'time': DateTime.now().millisecondsSinceEpoch,
    };
    final operation = _historyWrites.then((_) async {
      final previous = await _history.load(book.bookId);
      await _history.save({
        if (previous?['kind'] == 'book') ...previous!,
        ...snapshot,
      }, createHistory: true);
    });
    _historyWrites = operation.catchError((Object _) {});
    return _historyWrites;
  }

  ({int start, int end})? _sourceRangeForSpoken(
    ({int start, int end})? spoken,
  ) {
    final display = _displayContent;
    if (spoken == null || display == null || _text.isEmpty) return null;
    final source = display.source;
    final rawTitle = chapter.title;
    final hasTitle = _spokenTitleLength > 0;
    final titleSpokenEnd = !hasTitle
        ? 0
        : (_text.length > _spokenTitleLength
              ? _spokenTitleLength + 1
              : _spokenTitleLength);
    int? mappedStart;
    int? mappedEnd;
    if (hasTitle && spoken.end > 0 && spoken.start <= _spokenTitleLength) {
      mappedStart = spoken.start.clamp(0, rawTitle.length);
      if (spoken.end <= _spokenTitleLength) {
        mappedEnd = spoken.end.clamp(0, rawTitle.length);
      } else if (spoken.end <= titleSpokenEnd) {
        mappedEnd = rawTitle.length;
      }
    }
    final body = source.withoutLeadingTitle(rawTitle);
    var sourceStart = rawTitle.isEmpty ? 0 : rawTitle.length + 1;
    var spokenStart = hasTitle ? titleSpokenEnd : 0;
    var sourceCursor = 0;
    for (final block in body.blocks) {
      final sourceLength = block.readerText.length;
      if (block is ChapterParagraph) {
        while (sourceCursor < source.blocks.length &&
            !identical(source.blocks[sourceCursor], block)) {
          sourceCursor++;
        }
        final originalIndex = sourceCursor < source.blocks.length
            ? sourceCursor++
            : source.blocks.indexOf(block);
        if (originalIndex < 0 ||
            originalIndex >= display.content.blocks.length) {
          sourceStart += sourceLength + 1;
          continue;
        }
        final shown = display.content.blocks[originalIndex] as ChapterParagraph;
        final end = spokenStart + shown.text.length;
        if (mappedStart == null &&
            spoken.start >= spokenStart &&
            spoken.start <= end) {
          final local = (spoken.start - spokenStart).clamp(
            0,
            shown.text.length,
          );
          mappedStart =
              sourceStart +
              (display.paragraphMaps[originalIndex]?.toSource(
                    local,
                    bias: TextBoundaryBias.start,
                  ) ??
                  local);
        }
        if (mappedEnd == null && spoken.end <= end) {
          final local = (spoken.end - spokenStart).clamp(0, shown.text.length);
          mappedEnd =
              sourceStart +
              (display.paragraphMaps[originalIndex]?.toSource(
                    local,
                    bias: TextBoundaryBias.end,
                  ) ??
                  local);
        }
        spokenStart = end + 1;
      }
      sourceStart += sourceLength + 1;
    }
    if (mappedStart == null || mappedEnd == null || mappedEnd <= mappedStart) {
      return null;
    }
    return (start: mappedStart, end: mappedEnd);
  }

  void _publish({bool notification = true, bool seeked = false}) {
    if (closed) return;
    final spokenRange = sentenceHighlightRange(
      _text,
      offset: _offset,
      pieceStart: _pieceStart,
      pieceEnd: _pieceEnd,
      precise: _rangeCapable || _rangeSeen,
    );
    ListeningSession.instance.update(
      bookId: book.bookId,
      chapterId: chapter.itemId,
      chapterTitle: chapter.title,
      position: Duration.zero,
      duration: Duration.zero,
      playing: wantPlay && !loading && error == null,
      seeked: seeked,
      textProgress: progress,
      textReplacementRevision: book.replacementSnapshot.revision,
      sentenceRange: spokenRange,
      spokenTitleLength: _spokenTitleLength,
      sentenceSourceRange: _sourceRangeForSpoken(spokenRange),
    );
    if (completed) ListeningSession.instance.markCompleted();
    notifyListeners();
    if (notification) {
      _syncNotification();
    } else if (isAndroidPlatform &&
        (_textPercent != _publishedPercent ||
            _remainingBucketSeconds != _publishedBucketSeconds)) {
      // Range callbacks can arrive on every word. Coalesce them and send the
      // latest offset unless a pause, chapter or sentence update gets there first.
      _progressNotification ??= Timer(
        Duration(seconds: _estimatedDurationMs > 0 ? 1 : 5),
        _syncNotification,
      );
    }
  }

  int? get _textPercent => _text.isEmpty
      ? null
      : _offset.clamp(0, _text.length) * 100 ~/ _text.length;

  int get _estimatedPositionMs => (progress * _estimatedDurationMs).round();

  String get _notificationChapter {
    final title = chapter.title.trim();
    if (title.isEmpty && chapter.hasKnownIndex) return '第${index + 1}章';
    return title;
  }

  int? get _remainingBucketSeconds {
    if (_estimatedDurationMs == 0) return null;
    // Android passes the rate to ListenProgress as a Float. Rounding it the
    // same way matters at exact minute boundaries (e.g. 1.3x).
    _androidRate[0] = _rate;
    final remaining = _estimatedDurationMs - _estimatedPositionMs;
    // Keep the last two label changes in sync with ListenProgress on Android.
    if (remaining <= 0) return 0;
    if (remaining <= 10000 * _androidRate[0]) return 10;
    if (remaining < 60000 * _androidRate[0]) return 59;
    return (remaining / (60000 * _androidRate[0])).ceil() * 60;
  }

  void _syncNotification() {
    _progressNotification?.cancel();
    _progressNotification = null;
    _publishedPercent = _textPercent;
    _publishedBucketSeconds = _remainingBucketSeconds;
    _notificationQueue = _notificationQueue.then((_) async {
      if (closed) return;
      if (!isLinuxDesktop &&
          !AudioPreferences.instance.backgroundPlayback.value &&
          (!isIOSPlatform || !_appActive)) {
        await NativePlayer.stopListenForeground(owner: _mediaOwner);
      } else {
        await NativePlayer.startListenForeground(
          owner: _mediaOwner,
          linuxTts: !isHttpTts,
          linuxPlayerId: _httpPlayer?.playerId,
          linuxVolumeFallback: DesktopListeningVolume.level.value,
          minimumRate: 0.25,
          maximumRate: 4,
          title: book.title,
          episode: isAndroidPlatform
              ? _notificationChapter
              : '系统朗读 · ${chapter.title}',
          positionMs: _estimatedPositionMs,
          seekEnabled: !isAndroidPlatform || isHttpTts || _canSeekSpeech,
          durationMs: _estimatedDurationMs,
          speed: _estimatedDurationMs > 0 ? _rate : 1.0,
          chapterId: chapter.itemId,
          textProgressPercent: _textPercent,
          coverUrl: book.coverUrl,
          playing: wantPlay && !loading && error == null,
          playWhenReady: wantPlay && error == null && !completed,
          hasPrev: index > 0,
          hasNext: index + 1 < _chapters.length,
        );
      }
    });
  }

  void _replacementChanged() {
    if (closed ||
        book.replacementStore.snapshot.revision ==
            book.replacementSnapshot.revision) {
      return;
    }
    // The owner also closes this session; close() is idempotent.
    unawaited(close());
    onStop();
  }

  void _preferencesChanged() {
    if (closed) return;
    if (!_allowed) {
      unawaited(pause());
    } else {
      _publish();
    }
  }

  void _systemSessionChanged() {
    if (DesktopSystemSession.instance.suspended) _ready = false;
    didChangeAppLifecycleState(DesktopSystemSession.instance.lifecycle);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = playbackAppIsActive(state);
    if (isLinuxDesktop && state == AppLifecycleState.detached) {
      _visibilityResumeGeneration = null;
      unawaited(close());
      return;
    }
    if (isLinuxDesktop) {
      if (!_allowed && wantPlay) {
        _visibilityPause = _pauseForInterruption();
        _visibilityResumeGeneration = _generation;
      } else if (_allowed && _visibilityResumeGeneration != null) {
        unawaited(_resumeAfterVisibility());
      }
      return;
    }
    if (!_allowed) {
      // 切后台不是用户想停朗读（电话期间几乎必然走这一条）：按系统打断
      // 处理，等回到前台时若有欠下的 focus_resume 就补上续播。
      unawaited(_pauseForInterruption());
    } else if (_pendingFocusResume) {
      _pendingFocusResume = false;
      if (_resumeOnFocusGain) {
        _resumeOnFocusGain = false;
        unawaited(resume());
      }
    }
  }

  Future<void> _resumeAfterVisibility() async {
    final generation = _visibilityResumeGeneration;
    await _visibilityPause;
    if (closed ||
        !_allowed ||
        !NativePlayer.ownsRemoteOwner(_mediaOwner) ||
        generation == null ||
        generation != _generation ||
        _visibilityResumeGeneration != generation) {
      return;
    }
    _visibilityResumeGeneration = null;
    await resume();
  }

  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    final saved = _persistProgress();
    _unsubscribeOrder?.call();
    _unsubscribeOrder = null;
    _historyTimer?.cancel();
    _cancelSleepTimers();
    _sleepDeadline = null;
    _sleepChoice = const SleepTimerChoice.off();
    closed = true;
    _progressNotification?.cancel();
    _replacementCancellation?.cancel();
    book.replacementStore.changes.removeListener(_replacementChanged);
    ++_generation;
    _loadRequest?.cancel();
    _resetQueue(_offset);
    wantPlay = false;
    DesktopSystemSession.instance.removeListener(_systemSessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    AudioPreferences.instance.backgroundPlayback.removeListener(
      _preferencesChanged,
    );
    NativePlayer.clearRemoteCommandHandler(owner: _mediaOwner);
    ListeningSession.instance.clear();
    notifyListeners();
    // Do not await the EventChannel cancel: awaiting a platform-stream
    // subscription cancel stalls every later await in this zone (widget
    // tests hang in shutdown below), so fire it and forget it. Late events
    // are already ignored because `closed` is set above.
    unawaited(_subscription?.cancel());
    _subscription = null;
    try {
      await _engineCall<void>(() => SystemTts.shutdown());
    } catch (_) {}
    await saved;
    await _notificationQueue;
    await NativePlayer.stopListenForeground(owner: _mediaOwner);
    dispose();
  }
}
