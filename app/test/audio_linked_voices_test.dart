import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/audio_source_preferences.dart';
import 'package:fqapp/models/audio_time_track.dart';

import 'support/controlled_player.dart';
import 'support/flutter_test_compat.dart';

const _audioBook = '7239243941252598845';
const _novelBook = '7180279419959774247';
const _audioChapter = '7250158428088454201';
const _novelChapter = '7181453438667096588';

// Sanitized /tones response for the reported book, captured 2026-09-16.
Map<String, dynamic> _payload() =>
    jsonDecode(File('test/fixtures/linked_audio_tones.json').readAsStringSync())
        as Map<String, dynamic>;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
  });

  test('retains the twelve voices and the exact associated novel', () {
    final tones = AudioToneSet.fromPayload(_payload());
    expect(tones.hasFixedTone, isTrue);
    expect(tones.ttsTones, hasLength(12));
    expect(tones.relatedNovel?.id, _novelBook);
    expect(tones.relatedNovel?.title, '全球冰封：我打造了末日安全屋');
    expect(tones.narratorTones.single.id, _audioBook);
  });

  test('recovers the rounded novel ID from exact ebook metadata', () {
    final payload = _payload();
    (payload['data'] as Map).remove('relate_novel_bookid_str');
    expect(AudioToneSet.fromPayload(payload).relatedNovel?.id, _novelBook);
  });

  test('does not guess a novel ID when the rounded bucket is ambiguous', () {
    final payload = _payload();
    final data = payload['data'] as Map;
    data.remove('relate_novel_bookid_str');
    (data['book_infos'] as List).add({
      'book_id': '7180279419959774248',
      'is_ebook': '1',
      'book_name': '另一部小说',
    });
    expect(AudioToneSet.fromPayload(payload).relatedNovel, isNull);
  });

  test('does not mistake a recording for an associated ebook', () {
    final payload = _payload();
    final data = payload['data'] as Map;
    data.remove('relate_novel_bookid_str');
    for (final book in data['book_infos'] as List) {
      (book as Map)['is_ebook'] = '0';
    }
    expect(AudioToneSet.fromPayload(payload).relatedNovel, isNull);
  });

  test('zero means no associated novel, even with ebook metadata', () {
    final payload = _payload();
    final data = payload['data'] as Map;
    data['relate_novel_bookid_str'] = '0';
    data['relate_novel_bookid'] = 0;
    expect(AudioToneSet.fromPayload(payload).relatedNovel, isNull);
  });

  testWidgets('the reported recording lists all twelve intelligent voices', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    await _showVoices(tester);
    expect(find.text('真人讲书'), findsWidgets);
    // Both voice families share the same sheet.
    expect(
      find.descendant(
        of: find.byKey(const Key('voice_settings_surface')),
        matching: find.text('智能朗读'),
      ),
      findsOneWidget,
    );
    for (final tone in AudioToneSet.fromPayload(_payload()).ttsTones) {
      expect(find.byKey(ValueKey('voice_option_${tone.id}')), findsOneWidget);
    }
  });

  testWidgets('choosing TTS opens the novel chapter with the selected voice', (
    tester,
  ) async {
    final session = _Session();
    session.store.entries['audio:$_novelBook'] = {
      'id': 'audio:$_novelBook',
      'kind': 'audio',
      'chapterId': _novelChapter,
      'toneId': '64',
      'rate': 0.75,
      'position': 0,
    };
    await _mount(tester, session);
    session.players.single.emitPosition(const Duration(milliseconds: 37500));
    await _flush(tester);
    await tester.tap(find.byKey(const ValueKey('audio-speed')));
    await tester.pumpAndSettle();
    // 语速面板改成 0.1 一档的滑条，没有固定档位按钮可点。
    tester
        .widget<Slider>(find.byKey(const ValueKey('audio-speed-slider')))
        .onChanged!(1.5);
    await _flush(tester);
    await tester.pumpAndSettle();
    // 滑条面板选完不会自动关，先关掉再选音色，否则点击落在遮罩上。
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    await _chooseVoice(tester, '115');

    expect(session.directories, [_novelBook]);
    expect(session.requests, ['$_audioChapter:0', '$_novelChapter:115']);
    expect(find.byType(AudioPage), findsOneWidget);
    expect(find.byKey(ValueKey('audio_session_$_novelBook')), findsOneWidget);
    expect(find.byKey(const Key('audio_chapter_title')), findsOneWidget);
    expect(find.text('听书'), findsOneWidget);
    expect(find.byKey(const Key('audio_mode_tts')), findsNothing);
    expect(session.players.first.disposed, isTrue);
    expect(session.players.last.isPlaying, isTrue);
    expect(session.players.last.position, const Duration(milliseconds: 1));
    expect(session.players.last.rate, 1.5);
    expect(session.store.entries['audio:$_audioBook']?['position'], 37.5);
    expect(
      session.store.entries['audio:$_audioBook']?['chapterId'],
      _audioChapter,
    );
  });

  testWidgets('a paused recording stays paused when changing to TTS', (
    tester,
  ) async {
    final session = _Session();
    await _mount(tester, session);
    await tester.tap(find.byTooltip('暂停'));
    await _flush(tester);
    await _chooseVoice(tester, '96');
    expect(session.requests.last, '$_novelChapter:96');
    expect(session.players.last.isPlaying, isFalse);
  });

  testWidgets(
    'chapter-only open starts at zero instead of saved chapter time',
    (tester) async {
      final session = _Session(resumeSession: false);
      session.store.entries['audio:$_audioBook'] = {
        'id': 'audio:$_audioBook',
        'kind': 'audio',
        'chapterId': _audioChapter,
        'toneId': '0',
        'position': 37.5,
        'duration': 90,
      };

      await _mount(tester, session);

      expect(session.players.single.position, Duration.zero);
    },
  );

  testWidgets('retains the original player until the candidate advances', (
    tester,
  ) async {
    final session = _Session(advanceCandidates: false);
    await _mount(tester, session);
    await _showVoices(tester);
    await tester.tap(find.byKey(const ValueKey('voice_option_85')));
    await _flush(tester);
    expect(session.players, hasLength(2));
    expect(session.requests.last, '$_novelChapter:85');
    expect(session.players.first.disposed, isFalse);
    expect(find.byKey(ValueKey('audio_session_$_audioBook')), findsOneWidget);
    session.players.last.emitPosition(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    await _flush(tester);
    expect(session.players.first.disposed, isTrue);
    expect(find.byKey(ValueKey('audio_session_$_novelBook')), findsOneWidget);
  });

  testWidgets(
    'paused choice persists and delayed first-play failure restores recording',
    (tester) async {
      final session = _Session(advanceCandidates: false);
      await _mount(tester, session);
      final original = session.players.single;
      original.emitPosition(const Duration(seconds: 31));
      await _flush(tester);
      await tester.tap(find.byTooltip('暂停'));
      await _flush(tester);
      await _chooseVoice(tester, '96');
      final choice = await AudioSourcePreferences.instance.load(_novelBook);
      expect(choice?.bookId, _novelBook);
      expect(choice?.toneId, '96');
      final recordingAlias = await AudioSourcePreferences.instance.load(
        _audioBook,
      );
      expect(recordingAlias?.bookId, _novelBook);
      expect(recordingAlias?.toneId, '96');
      expect(original.disposed, isFalse);
      final candidate = session.players.last;
      await tester.tap(find.byTooltip('播放'));
      await _flush(tester);
      candidate.errors.add(StateError('late preparation failure'));
      await _flush(tester);
      await tester.pumpAndSettle();
      expect(candidate.disposed, isTrue);
      expect(original.disposed, isFalse);
      expect(original.position, const Duration(seconds: 31));
      expect(original.isPlaying, isTrue);
      expect(find.byKey(ValueKey('audio_session_$_audioBook')), findsOneWidget);
      expect(await AudioSourcePreferences.instance.load(_novelBook), isNull);
    },
  );

  testWidgets(
    'failed saved startup restores the original work and rejects stale voices',
    (tester) async {
      final staleExtras = Completer<AudioExtras>();
      await AudioSourcePreferences.instance.remember(
        const AudioSourceChoice(
          workId: _novelBook,
          kind: AudioSourceKind.intelligent,
          bookId: _novelBook,
          toneId: '96',
        ),
        aliases: [_audioBook],
      );
      final session = _Session(
        failInitialCreation: true,
        extras: (bookId) => bookId == _novelBook
            ? staleExtras.future
            : Future.value(
                const AudioExtras(
                  tones: AudioToneSet(
                    ttsTones: [AudioTone(id: '64', title: '原书音色')],
                  ),
                ),
              ),
      );

      await _mount(tester, session);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await _flush(tester);
        if (session.players.length >= 2 && session.players.last.isPlaying) {
          break;
        }
      }

      expect(session.requests, contains('preview:96'));
      expect(session.requests, contains('$_audioChapter:0'));
      expect(find.byKey(ValueKey('audio_session_$_audioBook')), findsOneWidget);

      staleExtras.complete(
        const AudioExtras(
          tones: AudioToneSet(
            ttsTones: [AudioTone(id: '777', title: '旧来源延迟音色')],
          ),
        ),
      );
      await _flush(tester);
      await _showVoices(tester);
      expect(find.byKey(const ValueKey('voice_option_777')), findsNothing);
    },
  );

  testWidgets(
    'switch maps the current text range instead of copying milliseconds',
    (tester) async {
      final session = _Session(
        tracks: (chapter, tone) async => AudioTimeTrack([
          AudioSyncPoint(
            startTime: chapter == _audioChapter ? 30000 : 12000,
            endTime: chapter == _audioChapter ? 40000 : 18000,
            startPara: 4,
            startParaOff: 8,
            endPara: 4,
            endParaOff: 20,
            novelItemId: _novelChapter,
          ),
        ]),
      );
      await _mount(tester, session);
      session.players.single.emitPosition(const Duration(seconds: 35));
      await _flush(tester);
      await _chooseVoice(tester, '96');
      expect(session.players.last.calls, contains('seek:12000ms'));
      expect(
        session.players.last.position,
        const Duration(milliseconds: 12001),
      );
      expect(session.players.first.disposed, isTrue);
    },
  );

  testWidgets(
    'candidate create failure retains the old source and permits retry',
    (tester) async {
      final session = _Session(failFirstCandidate: true);
      await _mount(tester, session);
      final original = session.players.single;
      await _chooseVoice(tester, '96');
      expect(original.disposed, isFalse);
      expect(original.isPlaying, isTrue);
      expect(find.byKey(ValueKey('audio_session_$_audioBook')), findsOneWidget);
      await _chooseVoice(tester, '96');
      expect(session.players, hasLength(3));
      expect(session.players.last.isPlaying, isTrue);
      expect(find.byKey(ValueKey('audio_session_$_novelBook')), findsOneWidget);
    },
  );

  testWidgets('a failed novel directory leaves the recording playable', (
    tester,
  ) async {
    final session = _Session(
      directory: (_) async => throw const FormatException('unavailable'),
    );
    await _mount(tester, session);
    await _chooseVoice(tester, '96');
    expect(session.requests, ['$_audioChapter:0']);
    expect(session.players.single.disposed, isFalse);
    expect(session.players.single.isPlaying, isTrue);
    expect(find.text('暂时无法切换声音，请稍后重试'), findsOneWidget);
  });

  testWidgets('cross-work cache hit checks the actual book identity', (
    tester,
  ) async {
    final fixture = File('test/fixtures/linked_audio_tones.json');
    final downloads = _SingleAudioDownloadStore(
      CachedAudioChapter(
        bookId: 'another-work',
        itemId: _novelChapter,
        toneId: '96',
        title: 'wrong work cache',
        index: 0,
        keyHex: '',
        bytes: fixture.lengthSync(),
        filePath: fixture.absolute.path,
        cachedAt: 1700000000000,
      ),
    );
    final session = _Session(downloadStore: downloads);
    await _mount(tester, session);

    await _chooseVoice(tester, '96');

    expect(session.requests, contains('$_novelChapter:96'));
    expect(
      session.players.last.calls,
      contains('create:https://example.invalid/$_novelChapter-96.mp3'),
    );
  });

  testWidgets(
    'choosing TTS keeps the voice sheet until the novel page is ready',
    (tester) async {
      final ready = Completer<List<Chapter>>();
      final session = _Session(directory: (_) => ready.future);
      await _mount(tester, session);
      await _showVoices(tester);
      await tester.tap(find.byKey(const ValueKey('voice_option_96')));
      await _flush(tester);
      expect(find.text('声音设置'), findsOneWidget);
      // 书名行按官方默认隐藏，改用面板仍在 + 播放器未释放来断言「停住」。
      expect(find.byKey(const ValueKey('voice_option_96')), findsOneWidget);
      expect(session.players, hasLength(1));
      expect(session.players.single.disposed, isFalse);

      ready.complete([
        Chapter(itemId: 'preview', title: '序章', volumeName: ''),
        Chapter(itemId: _novelChapter, title: '第1章 末世之后，我重生了', volumeName: ''),
      ]);
      await tester.pumpAndSettle();
      await _flush(tester);
      expect(find.text('声音设置'), findsNothing);
      expect(find.byType(AudioPage), findsOneWidget);
      expect(find.byKey(ValueKey('audio_session_$_novelBook')), findsOneWidget);
      // 官方书名行 b1g 默认 gone、页头中央是模式分段而非「听书」标题。
      expect(find.byKey(const Key('audio_chapter_title')), findsOneWidget);
      expect(find.text('听书'), findsOneWidget);
      expect(find.byKey(const Key('audio_mode_tts')), findsNothing);
    },
  );
}

Future<void> _showVoices(WidgetTester tester) async {
  final picker = find.byKey(const ValueKey('audio-voice'));
  await tester.ensureVisible(picker);
  await tester.tap(picker);
  await tester.pumpAndSettle();
}

Future<void> _chooseVoice(WidgetTester tester, String toneId) async {
  await _showVoices(tester);
  final choice = find.byKey(ValueKey('voice_option_$toneId'));
  await tester.ensureVisible(choice);
  await tester.tap(choice);
  await tester.pumpAndSettle();
  await _flush(tester);
  await tester.pumpAndSettle();
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

Future<void> _mount(WidgetTester tester, _Session session) async {
  await tester.binding.setSurfaceSize(const Size(430, 932));
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await _flush(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.binding.setSurfaceSize(null);
  });
  await tester.pumpWidget(session.app());
  await _flush(tester);
}

class _Session {
  _Session({
    this.directory,
    this.tracks,
    this.advanceCandidates = true,
    this.failFirstCandidate = false,
    this.failInitialCreation = false,
    this.resumeSession = true,
    this.downloadStore,
    this.extras,
  });

  final TimePointLoader? tracks;
  final bool advanceCandidates;
  final bool failFirstCandidate;
  final bool failInitialCreation;
  final bool resumeSession;
  final AudioDownloadStore? downloadStore;
  final Future<AudioExtras> Function(String)? extras;

  final Future<List<Chapter>> Function(String)? directory;
  final store = _Store();
  final players = <ControlledNativePlayer>[];
  final directories = <String>[];
  final requests = <String>[];

  Widget app() => MaterialApp(
    home: AudioPage(
      bookId: _audioBook,
      title: '冰河末世，我囤积了百亿物资',
      chapters: [
        Chapter(itemId: _audioChapter, title: '001 末世之后，我重生了', volumeName: ''),
      ],
      historyStore: store,
      downloadStore: downloadStore,
      resumeSession: resumeSession,
      timePointLoader: tracks,
      voicesLoader: () async => const [],
      extrasLoader:
          extras ??
          (bookId) async {
            final payload = _payload();
            if (bookId == _novelBook) {
              (payload['data'] as Map)['req_book_genre_type'] = 0;
            }
            return AudioExtras(tones: AudioToneSet.fromPayload(payload));
          },
      directoryLoader: (bookId) {
        directories.add(bookId);
        return directory?.call(bookId) ??
            Future.value([
              Chapter(itemId: 'preview', title: '序章', volumeName: ''),
              Chapter(
                itemId: _novelChapter,
                title: '第1章 末世之后，我重生了',
                volumeName: '',
              ),
            ]);
      },
      sourceLoader: (itemId, {toneId}) async {
        requests.add('$itemId:$toneId');
        return AudioSource(
          itemId: itemId,
          url: 'https://example.invalid/$itemId-$toneId.mp3',
          toneId: toneId ?? '0',
        );
      },
      playerFactory: () {
        final player = _SelectionPlayer(
          advance: players.isNotEmpty && advanceCandidates,
          failCreate: players.isEmpty
              ? failInitialCreation
              : players.length == 1 && failFirstCandidate,
        );
        players.add(player);
        return player;
      },
    ),
  );
}

class _Store extends ControlledReaderStore {
  final entries = <String, Map<String, dynamic>>{};

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async => entries[id];

  @override
  Future<void> addHistory(Map<String, dynamic> value) async {
    await super.addHistory(value);
    entries[value['id'] as String] = Map<String, dynamic>.from(value);
  }
}

class _SingleAudioDownloadStore implements AudioDownloadStore {
  _SingleAudioDownloadStore(this.cached);

  final CachedAudioChapter cached;

  @override
  bool isReady = true;

  @override
  final ValueNotifier<int> changes = ValueNotifier(0);

  @override
  Future<void> warmUp() async {}

  @override
  Future<Directory> directory() async => Directory.systemTemp;

  @override
  Future<void> ensureBook(CachedAudioBook book) async {}

  @override
  Future<void> saveChapter(CachedAudioChapter chapter) async {}

  @override
  Future<bool> isDownloaded(String itemId, {required String toneId}) async =>
      itemId == cached.itemId && toneId == cached.toneId;

  @override
  Future<CachedAudioChapter?> chapter(
    String itemId, {
    required String toneId,
  }) async =>
      itemId == cached.itemId && toneId == cached.toneId ? cached : null;

  @override
  Future<Set<String>> downloadedIds(
    String bookId, {
    required String toneId,
  }) async =>
      bookId == cached.bookId && toneId == cached.toneId ? {cached.itemId} : {};

  @override
  Future<void> removeChapter(String itemId, {required String toneId}) async {}

  @override
  Future<void> removeBook(String bookId, {required String toneId}) async {}

  @override
  Future<int> totalBytes() async => cached.bytes;
}

class _SelectionPlayer extends ControlledNativePlayer {
  _SelectionPlayer({required this.advance, required this.failCreate});
  final bool advance;
  final bool failCreate;
  @override
  Future<int> create(String url, String key, {int? startMs}) {
    if (failCreate) throw StateError('candidate create failure');
    return super.create(url, key, startMs: startMs);
  }

  @override
  Future<void> play() async {
    await super.play();
    if (advance) {
      scheduleMicrotask(
        () => emitPosition(position + const Duration(milliseconds: 1)),
      );
    }
  }
}
