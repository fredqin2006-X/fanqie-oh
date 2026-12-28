part of '../pages/audio_page.dart';

/// The observable landing describes the evidence used to choose a position.
class AudioSourceSelectionResult {
  const AudioSourceSelectionResult({
    required this.changed,
    required this.bookId,
    required this.toneId,
    required this.chapterId,
    required this.landingMode,
    required this.position,
  });
  final bool changed;
  final String bookId;
  final String toneId;
  final String chapterId;
  final String landingMode;
  final Duration position;
  bool get mapped => landingMode == 'text_range' || landingMode == 'paragraph';
}

typedef _TextAudioAnchor = ({String chapterId, int paragraph, int offset});
typedef _AudioLanding = ({Duration position, String mode});

class _AudioSelectionTransaction {
  _AudioSelectionTransaction(this.generation, this.oldPlayer);
  final int generation;
  final NativePlayer? oldPlayer;
  NativePlayer? player;
  final subscriptions = <StreamSubscription<dynamic>>[];
  final ready = Completer<void>();
  final cancelled = Completer<void>();
  Object? error;
  bool installed = false;
  bool finishing = false;
  bool preferenceSaved = false;
  Duration baseline = Duration.zero;
  AudioSourceChoice? previousChoice;
  AudioSourceChoice? choice;
  String sourceBookId = '';
  String sourceWorkId = '';
  final sourceAliases = <String>{};
  VoidCallback? restore;

  void fail(Object failure) {
    error ??= failure;
    if (!ready.isCompleted) ready.complete();
  }

  void paused() {
    if (!ready.isCompleted) ready.complete();
  }

  Future<void> cancelSubscriptions() async {
    await Future.wait([for (final sub in subscriptions) sub.cancel()]);
    subscriptions.clear();
  }
}

extension _AudioSourceSelection on _AudioPlaybackController {
  AudioSourcePreferences get _sourcePreferences =>
      request.sourcePreferences ?? AudioSourcePreferences.instance;

  String get _sourceWorkId =>
      _extras.tones.relatedNovel?.id ?? _workId ?? _bookId;

  _TextAudioAnchor? _captureTextAnchor(Duration position) {
    final index = _timeTrack.indexAt(position);
    if (index < 0) return null;
    final point = _timeTrack.points[index];
    final end =
        point.endTime ??
        (index + 1 < _timeTrack.points.length
            ? _timeTrack.points[index + 1].startTime
            : null);
    final chapterId = textChapterForPoint(_timeTrack, point);
    if (!point.isBody ||
        chapterId.isEmpty ||
        end == null ||
        position.inMilliseconds >= end) {
      return null;
    }
    return (
      chapterId: chapterId,
      paragraph: point.startPara,
      offset: point.startParaOff,
    );
  }

  Future<bool> _applyExplicitSourceRequest(AudioPage incoming) async {
    if (incoming.chapters.isEmpty) return false;
    final original = incoming
        .chapters[incoming.startIndex.clamp(0, incoming.chapters.length - 1)];
    if (incoming.bookId == _bookId) {
      final index = _chapters.indexWhere(
        (chapter) => chapter.itemId == original.itemId,
      );
      if (index < 0) return false;
      Duration? position = incoming.startPosition;
      if (position != null &&
          incoming.initialToneId != null &&
          incoming.initialToneId != _toneId) {
        final targetTrack = await _selectionTrack(
          AudioSourceChoice(
            workId: _sourceWorkId,
            kind: _mode == 'narrator'
                ? AudioSourceKind.narrator
                : AudioSourceKind.intelligent,
            bookId: _bookId,
            toneId: _toneId,
          ),
          original.itemId,
          _toneId,
        );
        final sourceTrack = await _selectionTrack(
          AudioSourceChoice(
            workId: _sourceWorkId,
            kind: AudioSourceKind.intelligent,
            bookId: _bookId,
            toneId: incoming.initialToneId!,
          ),
          original.itemId,
          incoming.initialToneId!,
        );
        final pointIndex = sourceTrack.indexAt(position);
        if (pointIndex < 0) return false;
        final point = sourceTrack.points[pointIndex];
        final end =
            point.endTime ??
            (pointIndex + 1 < sourceTrack.points.length
                ? sourceTrack.points[pointIndex + 1].startTime
                : null);
        if (!point.isBody || end == null || position.inMilliseconds >= end) {
          return false;
        }
        final mapped = startMsForTextAnchor(
          targetTrack,
          novelChapterId: textChapterForPoint(sourceTrack, point),
          paraIndex: point.startPara,
          offset: point.startParaOff,
        );
        if (mapped == null) return false;
        position = Duration(milliseconds: mapped);
      }
      await _openChapter(
        index,
        position: position,
        paragraph: incoming.startParagraph,
        fraction: incoming.startFraction,
        textChapterId: original.itemId,
        autoplay: incoming.autoplay,
        restoreHistory: false,
      );
      return true;
    }
    final index =
        _timeTrack.points.any(
          (point) => textChapterForPoint(_timeTrack, point) == original.itemId,
        )
        ? _index
        : -1;
    if (index < 0) return false;
    Duration? position;
    if (incoming.startParagraph case final paragraph?) {
      final ms = startMsForParagraph(
        _timeTrack,
        novelChapterId: original.itemId,
        paraIndex: paragraph.paraIndex,
        ordinal: paragraph.ordinal,
      );
      if (ms != null) position = Duration(milliseconds: ms);
    } else if (incoming.startPosition case final sourcePosition?) {
      final choice = AudioSourceChoice(
        workId: _sourceWorkId,
        kind: AudioSourceKind.intelligent,
        bookId: incoming.bookId,
        toneId: incoming.initialToneId ?? '0',
      );
      final track = await _selectionTrack(
        choice,
        original.itemId,
        choice.toneId,
      );
      final pointIndex = track.indexAt(sourcePosition);
      if (pointIndex >= 0) {
        final point = track.points[pointIndex];
        final end =
            point.endTime ??
            (pointIndex + 1 < track.points.length
                ? track.points[pointIndex + 1].startTime
                : null);
        if (point.isBody &&
            end != null &&
            sourcePosition.inMilliseconds < end) {
          final ms = startMsForTextAnchor(
            _timeTrack,
            novelChapterId: original.itemId,
            paraIndex: point.startPara,
            offset: point.startParaOff,
          );
          if (ms != null) position = Duration(milliseconds: ms);
        }
      }
    } else if (incoming.startFraction == null) {
      final first = _timeTrack.points
          .where(
            (point) =>
                point.isBody &&
                textChapterForPoint(_timeTrack, point) == original.itemId,
          )
          .firstOrNull;
      if (first != null) position = first.start;
    }
    if (position == null || _closed) return false;
    await _openChapter(index, position: position, autoplay: incoming.autoplay);
    return true;
  }

  Future<void> _startResolved() async {
    try {
      await ReaderChapterOrder.instance.load();
      final choice = await _sourcePreferences.load(request.bookId);
      if (_closed) return;
      if (choice != null) {
        try {
          await _resolveInitialSource(choice);
        } catch (error) {
          AppLog.w(
            'audio',
            'event=saved_source_unavailable '
                'target_book=${choice.bookId} error_type=${error.runtimeType}',
          );
        }
      }
      if (_closed) return;
      _settingsReady = _prepareSettings(forceToneId: _resolvedInitialTone);
      if (_chapters.isEmpty) {
        _update(() => _loading = false);
        return;
      }
      await _startOrdered();
    } catch (error) {
      if (!_closed) _fail(error, _generation);
    }
  }

  Future<void> _resolveInitialSource(AudioSourceChoice choice) async {
    final directory = await _selectionDirectory(choice.bookId);
    if (_closed || directory.isEmpty) throw StateError('声音目录不可用');
    final changed =
        choice.bookId != request.bookId ||
        choice.toneId != (request.initialToneId ?? '0');
    final explicit =
        !request.resumeSession ||
        request.startPosition != null ||
        request.startParagraph != null ||
        request.startFraction != null;
    final saved = await _history
        .load(choice.bookId)
        .catchError((Object _) => null);
    final originalChapter = _chapters.isEmpty ? null : _chapters[_index];
    // The request's source family belongs to the page the user opened. When a
    // saved work preference points at the related novel, the recording alias
    // is still a narrator request; conversely a novel request switching to a
    // narrator must resolve its anchor from the intelligent source.
    final originalKind = request.bookId == choice.workId
        ? AudioSourceKind.intelligent
        : AudioSourceKind.narrator;
    final originalTone = originalKind == AudioSourceKind.narrator
        ? '0'
        : (request.initialToneId ?? _toneId);
    int index;
    _TextAudioAnchor? anchor;
    if (explicit && originalChapter != null) {
      if (request.startParagraph case final paragraph?) {
        if (paragraph.paraIndex != null) {
          anchor = (
            chapterId: originalChapter.itemId,
            paragraph: paragraph.paraIndex!,
            offset: 0,
          );
        }
      } else if (changed && request.startPosition != null) {
        final original = AudioSourceChoice(
          workId: choice.workId,
          kind: originalKind,
          bookId: request.bookId,
          toneId: originalTone,
        );
        final track = await _selectionTrack(
          original,
          originalChapter.itemId,
          originalTone,
        );
        final pointIndex = track.indexAt(request.startPosition!);
        if (pointIndex >= 0) {
          final point = track.points[pointIndex];
          final end =
              point.endTime ??
              (pointIndex + 1 < track.points.length
                  ? track.points[pointIndex + 1].startTime
                  : null);
          final chapterId = textChapterForPoint(track, point);
          if (point.isBody &&
              chapterId.isNotEmpty &&
              end != null &&
              request.startPosition!.inMilliseconds < end) {
            anchor = (
              chapterId: chapterId,
              paragraph: point.startPara,
              offset: point.startParaOff,
            );
          }
        }
      } else if (changed && request.startParagraph == null) {
        final original = AudioSourceChoice(
          workId: choice.workId,
          kind: originalKind,
          bookId: request.bookId,
          toneId: originalTone,
        );
        final track = await _selectionTrack(
          original,
          originalChapter.itemId,
          original.toneId,
        );
        for (final point in track.points) {
          final chapterId = textChapterForPoint(track, point);
          final end =
              point.endTime ??
              (track.points.indexOf(point) + 1 < track.points.length
                  ? track.points[track.points.indexOf(point) + 1].startTime
                  : null);
          if (point.isBody && chapterId.isNotEmpty && end != null) {
            anchor = (
              chapterId: chapterId,
              paragraph: point.startPara,
              offset: point.startParaOff,
            );
            break;
          }
        }
      }
      final exact = directory.indexWhere(
        (c) => c.itemId == (anchor?.chapterId ?? originalChapter.itemId),
      );
      index = exact >= 0 ? exact : _narratorChapterIndex(directory);
    } else {
      index =
          resumeAudioChapterIndex(saved, directory) ??
          (choice.bookId == request.bookId
              ? _index.clamp(0, directory.length - 1)
              : 0);
    }
    final source = await _selectionSource(choice, directory[index].itemId);
    _AudioPlaybackController._validateAudioSource(
      source,
      directory[index].itemId,
    );
    if (_closed) return;
    Duration? position;
    if (explicit && changed) {
      final track = await _selectionTrack(
        choice,
        directory[index].itemId,
        source.toneId,
      );
      if (anchor == null && originalChapter != null) {
        final first = track.points
            .where(
              (point) =>
                  point.isBody &&
                  textChapterForPoint(track, point) == originalChapter.itemId,
            )
            .firstOrNull;
        if (first != null) {
          anchor = (
            chapterId: originalChapter.itemId,
            paragraph: first.startPara,
            offset: first.startParaOff,
          );
        }
      }
      final landing = _selectionLanding(
        track,
        anchor,
        null,
        directory,
        index,
        targetToneId: source.toneId,
      );
      // A chapter-only request can be preserved by exact chapter identity.
      // Estimated directory title/ordinal matches cannot prove the requested
      // reader chapter, so retain its original source when no mapping exists.
      if (choice.bookId != request.bookId &&
          choice.kind != AudioSourceKind.narrator &&
          !landing.mode.startsWith('text') &&
          landing.mode != 'paragraph' &&
          directory[index].itemId != originalChapter?.itemId) {
        throw StateError('所选声音无法定位请求章节');
      }
      position = landing.position;
      AppLog.d(
        'audio',
        'event=saved_source_anchor mode=${landing.mode} '
            'target_book=${choice.bookId} chapter=${directory[index].itemId} '
            'position_ms=${position.inMilliseconds}',
      );
    } else if (!explicit) {
      final sameChapter = resumeAudioChapterIndex(saved, directory) == index;
      final sameTone =
          (saved?['requestedToneId'] ?? saved?['toneId']) == source.toneId;
      position = sameChapter && sameTone
          ? _AudioPlaybackController._savedDuration(saved?['position'])
          : Duration.zero;
    }
    _startupPreferenceFallback = changed;
    _workId = choice.workId;
    _bookId = choice.bookId;
    _title = choice.title.isEmpty ? request.title : choice.title;
    _cover = choice.cover.isEmpty ? request.cover : choice.cover;
    _sourceChapters = List.unmodifiable(directory);
    _chapters = _sourceChapters;
    _index = index;
    _versionHasFixedTone = choice.kind == AudioSourceKind.narrator;
    _resolvedInitialTone = choice.toneId;
    _resolvedStartSource = source;
    if (changed || !explicit) {
      _resolvedStartPosition = position;
      _resolvedStartParagraph = null;
      _resolvedStartFraction = null;
    }
  }

  Future<void> _restoreOriginalStartup() async {
    _startupPreferenceFallback = false;
    ++_generation;
    ++_settingsGeneration;
    _cancelTrackRequests();
    await _releasePlayer();
    if (_closed) return;
    _bookId = request.bookId;
    _title = request.title;
    _cover = request.cover;
    _sourceChapters = List.unmodifiable(request.chapters);
    _chapters = _sourceChapters;
    _index = _chapters.isEmpty
        ? 0
        : request.startIndex.clamp(0, _chapters.length - 1);
    _resolvedInitialTone = request.initialToneId;
    _resolvedStartPosition = request.startPosition;
    _resolvedStartParagraph = request.startParagraph;
    _resolvedStartFraction = request.startFraction;
    _resolvedStartSource = null;
    _workId = null;
    _toneId = _requestedToneId = request.initialToneId ?? '0';
    _automaticTone = _requestedToneId == '0';
    _versionHasFixedTone = null;
    _extras = const AudioExtras();
    _voices = defaultAudioVoices;
    _restoredLocalVoice = null;
    _settingsReady = _prepareSettings(forceToneId: _resolvedInitialTone);
    if (!_closed && _chapters.isNotEmpty) await _startOrdered();
  }

  Future<List<Chapter>> _selectionDirectory(String bookId) async {
    if (bookId == _bookId) return _sourceChapters;
    if (request.directoryLoader case final loader?) {
      return loader(bookId).timeout(const Duration(seconds: 20));
    }
    if (_offline) throw StateError('所选声音的目录离线不可用');
    return _defaultDirectory(bookId).timeout(const Duration(seconds: 20));
  }

  Future<AudioTimeTrack> _selectionTrack(
    AudioSourceChoice choice,
    String chapterId,
    String toneId,
  ) async {
    try {
      if (request.timePointLoader case final loader?) {
        return await loader(
          chapterId,
          toneId,
        ).timeout(const Duration(seconds: 8));
      }
      if (_offline) return AudioTimeTrack.empty;
      return await ApiClient.instance
          .chapterTimePoints(
            choice.bookId,
            chapterId,
            toneId: toneId,
            reqType: choice.kind == AudioSourceKind.narrator ? 2 : 3,
          )
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      return AudioTimeTrack.empty;
    }
  }

  Future<AudioSource> _selectionSource(
    AudioSourceChoice choice,
    String chapterId,
  ) async {
    final local = await _localSource(
      chapterId,
      choice.toneId,
      bookId: choice.bookId,
    );
    if (local != null) return local;
    if (request.sourceLoader case final loader?) {
      final fixed = request.sourceLoaderToneId;
      if (fixed != null &&
          (choice.bookId != request.bookId || choice.toneId != fixed)) {
        throw StateError('所选声音未缓存');
      }
      final source = await loader(
        chapterId,
        toneId: choice.toneId,
      ).timeout(const Duration(seconds: 30));
      if (choice.toneId != '0' && source.toneId != choice.toneId) {
        throw StateError('所选声音不可用');
      }
      return source;
    }
    return _fetchSource(choice.bookId, chapterId, choice.toneId);
  }

  int _selectionChapter(List<Chapter> chapters, _TextAudioAnchor? anchor) {
    final exact = chapters.indexWhere(
      (chapter) =>
          chapter.itemId == (anchor?.chapterId ?? _chapters[_index].itemId),
    );
    return exact >= 0 ? exact : _narratorChapterIndex(chapters);
  }

  _AudioLanding _selectionLanding(
    AudioTimeTrack track,
    _TextAudioAnchor? anchor,
    Map<String, dynamic>? saved,
    List<Chapter> chapters,
    int index, {
    required String targetToneId,
  }) {
    if (anchor != null) {
      final range = startMsForTextAnchor(
        track,
        novelChapterId: anchor.chapterId,
        paraIndex: anchor.paragraph,
        offset: anchor.offset,
      );
      if (range != null) {
        return (position: Duration(milliseconds: range), mode: 'text_range');
      }
      final paragraph = startMsForParagraph(
        track,
        novelChapterId: anchor.chapterId,
        paraIndex: anchor.paragraph,
        ordinal: -1,
      );
      if (paragraph != null) {
        return (position: Duration(milliseconds: paragraph), mode: 'paragraph');
      }
    }
    final savedTone = saved?['requestedToneId'] ?? saved?['toneId'];
    if (resumeAudioChapterIndex(saved, chapters) == index &&
        savedTone is String &&
        savedTone == targetToneId) {
      return (
        position: _AudioPlaybackController._savedDuration(saved?['position']),
        mode: 'target_history',
      );
    }
    return (position: Duration.zero, mode: 'chapter_start');
  }

  Future<void> _rememberSource(
    AudioSourceChoice choice, {
    Iterable<String>? aliases,
  }) async {
    try {
      await _sourcePreferences.remember(
        choice,
        aliases:
            aliases ??
            [
              _bookId,
              if (_extras.tones.relatedNovel case final novel?) novel.id,
            ],
      );
    } catch (error) {
      AppLog.w(
        'audio',
        'event=source_preference_write_failed '
            'error_type=${error.runtimeType}',
      );
    }
  }

  Future<AudioSourceSelectionResult> _selectSource(
    AudioSourceChoice choice, {
    bool remember = true,
  }) async {
    if (_closed || _switchingVersion) throw StateError('声音正在切换');
    if (choice.bookId == _bookId &&
        (choice.toneId == _toneId ||
            (choice.kind == AudioSourceKind.narrator && _hasFixedTone))) {
      if (!_ready) throw StateError('当前声音尚未就绪');
      _automaticTone = false;
      if (remember) await _rememberSource(choice);
      return AudioSourceSelectionResult(
        changed: false,
        bookId: _bookId,
        toneId: _toneId,
        chapterId: _chapters[_index].itemId,
        landingMode: 'unchanged',
        position: _player!.position,
      );
    }
    // Keep one proven fallback. A second choice replaces a paused unproven
    // target only after its retained fallback has been restored.
    if (_stagedSelection?.installed == true) {
      await _rollbackSourceSelection(_stagedSelection!, resume: false);
    }
    final transaction = _AudioSelectionTransaction(_generation, _player);
    _stagedSelection = transaction;
    _update(() => _switchingVersion = true);
    bool current() =>
        !_closed &&
        identical(_stagedSelection, transaction) &&
        transaction.generation == _generation;
    try {
      transaction.previousChoice = await _sourcePreferences.load(_sourceWorkId);
      transaction.sourceBookId = _bookId;
      transaction.sourceWorkId = _sourceWorkId;
      transaction.sourceAliases
        ..add(_bookId)
        ..add(_sourceWorkId)
        ..addAll(
          _extras.tones.relatedNovel == null
              ? const <String>[]
              : <String>[_extras.tones.relatedNovel!.id],
        );
      final directory = await _selectionDirectory(choice.bookId);
      if (!current()) throw StateError('声音切换已取消');
      if (directory.isEmpty) throw const FormatException('所选声音版本暂无目录');
      final ordered = ReaderChapterOrder.instance.chapters(
        choice.bookId,
        directory,
      );
      var anchor = _captureTextAnchor(_player?.position ?? _position.value);
      final index = _selectionChapter(ordered, anchor);
      final chapterId = ordered[index].itemId;
      final currentChapterId = _chapters.isEmpty
          ? null
          : _chapters[_index].itemId;
      final currentChapterCompleted =
          _completed && currentChapterId == chapterId;
      var saved = await _history
          .load(choice.bookId)
          .catchError((Object _) => null);
      final source = await _selectionSource(choice, chapterId);
      if (!current()) throw StateError('声音切换已取消');
      _AudioPlaybackController._validateAudioSource(source, chapterId);
      final track = await _selectionTrack(choice, chapterId, source.toneId);
      if (!current()) throw StateError('声音切换已取消');
      if (isIOSPlatform && !_appActive) throw StateError('请回到前台切换声音');
      final player = transaction.player =
          request.playerFactory?.call() ?? NativePlayer(audioOnly: true);
      player.iosMediaOwner = _mediaOwner;
      transaction.subscriptions.add(
        player.errorStream.listen(transaction.fail),
      );
      await player.create(source.url, source.keyHex);
      if (!current()) throw StateError('声音切换已取消');
      if (player.lastError case final error?) throw error;
      if (transaction.error case final error?) throw error;
      await player.setRate(_rate);
      if (!current()) throw StateError('声音切换已取消');
      // Freeze the old source only when the candidate is configured. Position
      // can advance during network preparation, so capture the anchor again.
      await transaction.oldPlayer?.pause();
      if (!current()) throw StateError('声音切换已取消');
      anchor = _captureTextAnchor(
        transaction.oldPlayer?.position ?? _position.value,
      );
      var landing = _selectionLanding(
        track,
        anchor,
        saved,
        ordered,
        index,
        targetToneId: source.toneId,
      );
      final duration = player.duration > Duration.zero
          ? player.duration
          : source.duration ?? Duration.zero;
      landing = (
        position: _AudioPlaybackController._boundedPosition(
          landing.position,
          duration,
        ),
        mode: landing.mode,
      );
      if (currentChapterCompleted && landing.mode == 'chapter_start') {
        landing = (position: duration, mode: 'completed_current');
      }
      transaction.baseline = landing.position;
      await player.seek(landing.position);
      if (!current()) throw StateError('声音切换已取消');
      if (player.lastError case final error?) throw error;
      if (transaction.error case final error?) throw error;
      await _persistProgress();
      if (!current()) throw StateError('声音切换已取消');
      transaction.choice = AudioSourceChoice(
        workId: choice.workId,
        kind: choice.kind,
        bookId: choice.bookId,
        toneId: choice.kind == AudioSourceKind.narrator ? '0' : source.toneId,
        title: choice.title,
        cover: choice.cover,
      );
      transaction.subscriptions.add(
        player.positionStream.listen((position) {
          if (player.playing &&
              !player.buffering &&
              _wantPlay &&
              position > transaction.baseline &&
              !transaction.ready.isCompleted) {
            transaction.ready.complete();
          }
        }),
      );
      if (isMediaDesktop) {
        await DesktopListeningVolume.apply(player);
        if (!current()) throw StateError('声音切换已取消');
      }
      if (_wantPlay) {
        await player.play();
        if (!_wantPlay) await player.pause();
        if (player.lastError case final error?) throw error;
        if (!transaction.ready.isCompleted && _wantPlay) {
          await Future.any<void>([
            transaction.ready.future.timeout(const Duration(seconds: 20)),
            transaction.cancelled.future,
          ]);
        }
        if (!current()) throw StateError('声音切换已取消');
        if (transaction.error case final error?) throw error;
      }
      _installSourceSelection(
        transaction,
        choice,
        source,
        directory,
        ordered,
        index,
        track,
        duration,
        landing.position,
        (landing.mode == 'target_history' && saved?['completed'] == true) ||
            (landing.mode == 'completed_current' && currentChapterCompleted),
      );
      final result = AudioSourceSelectionResult(
        changed: true,
        bookId: _bookId,
        toneId: _toneId,
        chapterId: chapterId,
        landingMode: landing.mode,
        position: landing.position,
      );
      AppLog.d(
        'audio',
        'event=source_selected '
            'source_book=${request.bookId} target_book=$_bookId '
            'target_tone=$_toneId chapter=$chapterId mode=${landing.mode} '
            'position_ms=${landing.position.inMilliseconds}',
      );
      if (remember) {
        transaction.preferenceSaved = true;
        await _rememberSource(
          transaction.choice!,
          aliases: transaction.sourceAliases,
        );
      }
      if (_wantPlay &&
          player.playing &&
          !player.buffering &&
          player.position > transaction.baseline) {
        unawaited(_finishSourceSelection(transaction));
      }
      return result;
    } catch (_) {
      if (identical(_stagedSelection, transaction)) {
        await _rollbackSourceSelection(transaction);
      } else {
        await transaction.player?.dispose();
      }
      rethrow;
    } finally {
      _update(() => _switchingVersion = false);
    }
  }

  /// Metadata is installed once; the closure owns the exact old live state for
  /// paused first-play rollback. Sleep timers and current intent stay live.
  void _installSourceSelection(
    _AudioSelectionTransaction transaction,
    AudioSourceChoice choice,
    AudioSource source,
    List<Chapter> directory,
    List<Chapter> ordered,
    int index,
    AudioTimeTrack track,
    Duration duration,
    Duration position,
    bool completedTarget,
  ) {
    final bookId = _bookId, title = _title, cover = _cover;
    final sourceChapters = _sourceChapters, chapters = _chapters;
    final oldIndex = _index, activeIndex = _activeIndex;
    final tone = _toneId,
        requested = _requestedToneId,
        automatic = _automaticTone;
    final fixed = _versionHasFixedTone, extras = _extras, voices = _voices;
    final localVoice = _restoredLocalVoice, rate = _rate;
    final autoAdvance = _autoAdvance,
        shelf = _inShelf,
        previousCompleted = _completed;
    final oldPosition = transaction.oldPlayer?.position ?? _position.value;
    final oldDuration = _duration,
        subtitles = _subtitles,
        timeTrack = _timeTrack;
    final estimated = _subtitlesEstimated, trackReady = _timeTrackReady;
    final excerpt = _excerpt, played = _hasPlayed, skip = _skipPoints;
    final outro = _skipOutroFired, error = _error, workId = _workId;
    final discovery = _voiceDiscoveryState, switched = _toneSwitchedForChapter;
    transaction.restore = () {
      _bookId = bookId;
      _title = title;
      _cover = cover;
      _sourceChapters = sourceChapters;
      _chapters = chapters;
      _index = oldIndex;
      _activeIndex = activeIndex;
      _toneId = tone;
      _requestedToneId = requested;
      _automaticTone = automatic;
      _versionHasFixedTone = fixed;
      _extras = extras;
      _voices = voices;
      _restoredLocalVoice = localVoice;
      _rate = rate;
      _autoAdvance = autoAdvance;
      _inShelf = shelf;
      _completed = previousCompleted;
      _position.value = oldPosition;
      _duration = oldDuration;
      _subtitles = subtitles;
      _timeTrack = timeTrack;
      _subtitlesEstimated = estimated;
      _timeTrackReady = trackReady;
      _excerpt = excerpt;
      _hasPlayed = played;
      _skipPoints = skip;
      _skipOutroFired = outro;
      _error = error;
      _workId = workId;
      _voiceDiscoveryState = discovery;
      _toneSwitchedForChapter = switched;
    };
    ++_generation;
    ++_settingsGeneration;
    ++_seekGeneration;
    _discardNextAudio();
    _resetTrackRecovery(this);
    _cancelTrackRequests();
    for (final sub in _subscriptions) {
      unawaited(sub.cancel());
    }
    _subscriptions.clear();
    _saveTimer?.cancel();
    _listenTime.stop();
    _bookId = choice.bookId;
    _workId = choice.workId;
    _title = choice.title.isEmpty ? title : choice.title;
    _cover = choice.cover.isEmpty ? cover : choice.cover;
    _sourceChapters = List.unmodifiable(directory);
    _chapters = ordered;
    _index = index;
    _activeIndex = index;
    _toneId = source.toneId;
    _requestedToneId = choice.toneId;
    _automaticTone = false;
    _restoredLocalVoice = null;
    _versionHasFixedTone = choice.kind == AudioSourceKind.narrator;
    _extras = choice.bookId == bookId ? extras : const AudioExtras();
    _voices = choice.bookId == bookId ? voices : defaultAudioVoices;
    _position.value = position;
    _duration = duration;
    _completed = completedTarget;
    if (completedTarget) _wantPlay = false;
    _subtitles = SubtitleTrack.empty;
    _subtitlesEstimated = false;
    _timeTrack = track;
    _timeTrackReady = true;
    _excerpt = '';
    _hasPlayed = transaction.player!.playing;
    _skipPoints = AudioSkipPoints(
      introSeconds: AudioPreferences.instance.skipIntroSeconds(_bookId),
      outroSeconds: AudioPreferences.instance.skipOutroSeconds(_bookId),
    );
    _skipOutroFired = false;
    _error = null;
    _loading = false;
    _player = transaction.player;
    transaction.installed = true;
    _subscribe(_player!, _generation);
    _bindChapterOrder();
    _publishReadAlong();
    _publishMoreState();
    _publishListeningSession(playing: _player!.playing && _wantPlay);
    _syncForeground();
    _syncListenClock();
    final generation = _generation;
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_current(generation) && _player!.playing) {
        unawaited(_persistProgress());
        _syncForeground();
      }
    });
    unawaited(_loadExcerpt(ordered[index].itemId));
    unawaited(_publishExtras(_loadExtrasSafely(), _settingsGeneration));
    final cancellation = _trackCancellation = Completer<void>();
    unawaited(
      _refreshSubtitles(
        generation,
        ordered[index].itemId,
        source.toneId,
        cancellation.future,
      ),
    );
  }

  Future<void> _finishSourceSelection(
    _AudioSelectionTransaction transaction,
  ) async {
    if (!identical(_stagedSelection, transaction) || transaction.finishing) {
      return;
    }
    transaction.finishing = true;
    _stagedSelection = null;
    await transaction.cancelSubscriptions();
    await transaction.oldPlayer?.dispose();
  }

  Future<void> _rollbackSourceSelection(
    _AudioSelectionTransaction transaction, {
    bool resume = true,
  }) async {
    if (!identical(_stagedSelection, transaction) || transaction.finishing) {
      return;
    }
    transaction.finishing = true;
    _stagedSelection = null;
    if (!transaction.cancelled.isCompleted) transaction.cancelled.complete();
    await transaction.cancelSubscriptions();
    if (transaction.installed) {
      ++_generation;
      ++_settingsGeneration;
      for (final sub in _subscriptions) {
        await sub.cancel();
      }
      _subscriptions.clear();
      _cancelTrackRequests();
      _resetTrackRecovery(this);
      _saveTimer?.cancel();
      transaction.restore?.call();
      _player = transaction.oldPlayer;
      _loading = false;
      if (_player != null) _subscribe(_player!, _generation);
      _bindChapterOrder();
      final generation = _generation;
      _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (_current(generation) && _player?.playing == true) {
          unawaited(_persistProgress());
          _syncForeground();
        }
      });
      if (transaction.preferenceSaved) {
        try {
          final previous = transaction.previousChoice;
          if (previous != null) {
            await _sourcePreferences.remember(previous);
          } else {
            await _sourcePreferences.forget(transaction.choice!.workId);
          }
        } catch (_) {
          /* Playback restoration must survive storage failure. */
        }
      }
    }
    try {
      await transaction.player?.dispose();
    } catch (_) {}
    if (!_closed && resume && _wantPlay && _player != null) {
      try {
        await _play(_player!, _generation);
      } catch (_) {}
    }
    if (!_closed) {
      _publishReadAlong();
      _publishMoreState();
      _syncForeground();
      _publishListeningSession(playing: _player?.playing == true && _wantPlay);
      _syncListenClock();
      _update(() {});
    }
  }

  Future<void> _cancelSourceSelection() async {
    final transaction = _stagedSelection;
    if (transaction == null) return;
    _stagedSelection = null;
    transaction.finishing = true;
    if (!transaction.cancelled.isCompleted) transaction.cancelled.complete();
    await transaction.cancelSubscriptions();
    if (transaction.installed) {
      await transaction.oldPlayer?.dispose();
    } else {
      await transaction.player?.dispose();
    }
  }
}
