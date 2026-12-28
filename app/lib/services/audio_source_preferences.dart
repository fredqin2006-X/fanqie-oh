import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// A narrator is a recording book, while an intelligent voice is a tone on
/// the novel. Keep both identities even when they share one voice picker.
enum AudioSourceKind { intelligent, narrator }

class AudioSourceChoice {
  const AudioSourceChoice({
    required this.workId,
    required this.kind,
    required this.bookId,
    required this.toneId,
    this.title = '',
    this.cover = '',
  });

  final String workId;
  final AudioSourceKind kind;
  final String bookId;
  final String toneId;
  final String title;
  final String cover;

  Map<String, Object> toJson() => {
    'workId': workId,
    'kind': kind.name,
    'bookId': bookId,
    'toneId': toneId,
    'title': title,
    'cover': cover,
  };

  static AudioSourceChoice? fromJson(Object? value) {
    if (value is! Map) return null;
    final workId = value['workId'];
    final bookId = value['bookId'];
    final toneId = value['toneId'];
    final kind = switch (value['kind']) {
      'intelligent' => AudioSourceKind.intelligent,
      'narrator' => AudioSourceKind.narrator,
      _ => null,
    };
    if (workId is! String ||
        workId.trim().isEmpty ||
        bookId is! String ||
        bookId.trim().isEmpty ||
        toneId is! String ||
        toneId.trim().isEmpty ||
        kind == null ||
        (kind == AudioSourceKind.narrator && toneId != '0')) {
      return null;
    }
    return AudioSourceChoice(
      workId: workId,
      kind: kind,
      bookId: bookId,
      toneId: toneId,
      title: value['title'] is String ? value['title'] as String : '',
      cover: value['cover'] is String ? value['cover'] as String : '',
    );
  }
}

/// Explicit voice choices outlive playback history trimming. This stores no
/// playback position and never changes the identities used for audio caches.
/// Aliases are registered only from exact, known work/recording relationships.
class AudioSourcePreferences {
  AudioSourcePreferences({Future<SharedPreferences> Function()? preferences})
    : _preferences = preferences ?? SharedPreferences.getInstance;

  static final instance = AudioSourcePreferences();
  static const storageKey = 'audio_work_source_choices_v1';

  final Future<SharedPreferences> Function() _preferences;
  Future<void>? _writes;

  Map<String, dynamic> _read(SharedPreferences preferences) {
    try {
      final raw = preferences.getString(storageKey);
      if (raw == null) return {};
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  Future<AudioSourceChoice?> load(String bookId) async {
    final pending = _writes;
    if (pending != null) await pending;
    try {
      final data = _read(await _preferences());
      final aliases = data['aliases'];
      final choices = data['choices'];
      if (choices is! Map) return null;
      final alias = aliases is Map ? aliases[bookId] : null;
      final workId = alias is String ? alias : bookId;
      final choice = AudioSourceChoice.fromJson(choices[workId]);
      return choice?.workId == workId ? choice : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> remember(
    AudioSourceChoice choice, {
    Iterable<String> aliases = const [],
  }) {
    if (AudioSourceChoice.fromJson(choice.toJson()) == null) {
      return Future<void>.error(ArgumentError('Invalid audio source choice'));
    }
    final knownIds = {...aliases, choice.workId, choice.bookId}
      ..removeWhere((id) => id.trim().isEmpty);
    return _write((data) {
      final previousAliases = data['aliases'];
      final previousChoices = data['choices'];
      final aliasMap = <String, dynamic>{
        if (previousAliases is Map<String, dynamic>) ...previousAliases,
        for (final id in knownIds) id: choice.workId,
      };
      data['aliases'] = aliasMap;
      data['choices'] = <String, dynamic>{
        if (previousChoices is Map<String, dynamic>) ...previousChoices,
        choice.workId: choice.toJson(),
      };
    });
  }

  /// Forget an unusable selection for the whole known work; keep unrelated
  /// works and all per-recording playback histories untouched.
  Future<void> forget(String bookId) => _write((data) {
    final aliases = data['aliases'];
    final choices = data['choices'];
    final alias = aliases is Map ? aliases[bookId] : null;
    final workId = alias is String ? alias : bookId;
    if (choices is Map) choices.remove(workId);
    if (aliases is Map) {
      aliases.removeWhere((key, value) => key == bookId || value == workId);
    }
  });

  Future<void> _write(void Function(Map<String, dynamic>) update) {
    Future<void> write() async {
      final preferences = await _preferences();
      final data = _read(preferences);
      update(data);
      if (!await preferences.setString(storageKey, jsonEncode(data))) {
        throw StateError('Could not save audio source choice');
      }
    }

    final pending = _writes;
    final next = pending == null ? write() : pending.then((_) => write());
    // A failed write must not prevent later choices from being saved.
    final settled = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _writes = settled;
    unawaited(
      settled.then((_) {
        if (identical(_writes, settled)) _writes = null;
      }),
    );
    return next;
  }
}
