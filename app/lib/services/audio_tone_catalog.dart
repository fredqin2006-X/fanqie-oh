import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/audio_extra.dart';

/// Local catalog of 智能朗读 voices shared by settings and the player.
///
/// The backend only exposes voices per book (`/api/v1/books/{id}/tones`); no
/// global voice-list endpoint exists. The settings page still has to show the
/// full voice family offline, so this service keeps a small built-in seed plus
/// a local cache of every successful tones response. Tone ids are the stable
/// identity; titles/badges/descriptions are display metadata refreshed from
/// the latest response.
class AudioToneCatalog {
  AudioToneCatalog._();

  static final AudioToneCatalog instance = AudioToneCatalog._();

  static const storageKey = 'audio_tone_catalog_v1';

  /// Known voices as returned by real `/tones` responses. This makes the
  /// settings page complete on a fresh install and fully usable offline.
  static const List<AudioTone> _seed = [
    AudioTone(
      id: '85',
      title: '多角色对话新旁白',
      description: '著名配音老师旁白音色',
      badge: '最新',
      isMultiTone: true,
      gender: 0,
    ),
    AudioTone(
      id: '96',
      title: '多角色对话升级版',
      description: '自然流畅',
      badge: '',
      isMultiTone: true,
      gender: 0,
    ),
    AudioTone(
      id: '57',
      title: '多角色对话',
      description: '多人演绎',
      badge: '',
      isMultiTone: true,
      gender: 0,
    ),
    AudioTone(
      id: '74',
      title: '成熟大叔音升级版',
      description: '超自然',
      badge: '',
      isMultiTone: false,
      gender: 1,
    ),
    AudioTone(
      id: '64',
      title: '成熟大叔音',
      description: '经典',
      badge: '',
      isMultiTone: false,
      gender: 1,
    ),
    AudioTone(
      id: '115',
      title: '从容淑女音',
      description: '自然清晰',
      badge: '上新',
      isMultiTone: false,
      gender: 1,
    ),
    AudioTone(
      id: '1',
      title: '甜美少女音',
      description: '感染力',
      badge: '',
      isMultiTone: false,
      gender: 2,
    ),
    AudioTone(
      id: '100',
      title: '俏皮御姐音',
      description: '灵慧之声',
      badge: '上新',
      isMultiTone: false,
      gender: 2,
    ),
    AudioTone(
      id: '5',
      title: '开朗青年音',
      description: '轻快',
      badge: '',
      isMultiTone: false,
      gender: 1,
    ),
    AudioTone(
      id: '2',
      title: '清亮青叔音',
      description: '活力',
      badge: '',
      isMultiTone: false,
      gender: 1,
    ),
    AudioTone(
      id: '6',
      title: '温柔淑女音',
      description: '温暖',
      badge: '',
      isMultiTone: false,
      gender: 2,
    ),
    AudioTone(
      id: '29',
      title: '儒雅大叔音',
      description: '自然',
      badge: '',
      isMultiTone: false,
      gender: 1,
    ),
  ];

  final ValueNotifier<List<AudioTone>> tones = ValueNotifier(
    List.unmodifiable(_seed),
  );

  bool _loaded = false;
  Future<void>? _loading;

  Future<void> load() {
    if (_loaded) return Future.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.get(storageKey);
      if (raw is String && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final stored = <AudioTone>[];
          for (final entry in decoded) {
            final tone = AudioTone.fromRaw(entry);
            if (tone == null || tone.id.trim().isEmpty) continue;
            stored.add(tone);
          }
          if (stored.isNotEmpty) {
            _setTones(_merge(stored, tones.value));
          }
        }
      }
    } catch (_) {
      // Keep the built-in seed when the cache is corrupt or offline storage is
      // unavailable; settings stays complete and playable without network.
    } finally {
      _loaded = true;
      _loading = null;
    }
  }

  /// Merges a successful `/tones` response into the catalog and persists it.
  ///
  /// The most recently observed book's voices move to the front in response
  /// order, mirroring its player sheet; other known voices remain available.
  Future<void> recordTones(Iterable<AudioTone> incoming) async {
    final clean = <AudioTone>[];
    for (final tone in incoming) {
      final id = tone.id.trim();
      if (id.isEmpty || id == '0') continue;
      clean.add(tone);
    }
    if (clean.isEmpty) return;
    await load();
    final merged = _merge(clean, tones.value);
    _setTones(merged);
    await _persist(merged);
  }

  Future<void> _persist(List<AudioTone> list) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        storageKey,
        jsonEncode([for (final tone in list) _toJson(tone)]),
      );
    } catch (_) {
      // The in-memory catalog still works; the next response retries saving.
    }
  }

  static List<AudioTone> _merge(
    List<AudioTone> first,
    List<AudioTone> existing,
  ) {
    final seen = <String>{};
    final merged = <AudioTone>[];
    for (final tone in first) {
      final id = tone.id.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      merged.add(tone);
    }
    for (final tone in existing) {
      final id = tone.id.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      merged.add(tone);
    }
    return List.unmodifiable(merged);
  }

  void _setTones(List<AudioTone> next) {
    if (_sameTones(tones.value, next)) return;
    tones.value = next;
  }

  static bool _sameTones(List<AudioTone> a, List<AudioTone> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final left = a[i];
      final right = b[i];
      if (left.id != right.id ||
          left.title != right.title ||
          left.description != right.description ||
          left.badge != right.badge ||
          left.iconUrl != right.iconUrl ||
          left.isMultiTone != right.isMultiTone ||
          left.gender != right.gender) {
        return false;
      }
    }
    return true;
  }

  static Map<String, Object> _toJson(AudioTone tone) => {
    'id': tone.id,
    'title': tone.title,
    'description': tone.description,
    'badge': tone.badge,
    'icon_url': tone.iconUrl,
    'is_multi_tone': tone.isMultiTone,
    'tone_gender': tone.gender,
  };

  /// 重置测试状态，让下一次 [load] 重新读取 SharedPreferences。
  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _loading = null;
    tones.value = List.unmodifiable(_seed);
  }
}
