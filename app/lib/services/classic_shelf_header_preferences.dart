import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Presentation arrangements for the classic shelf header.
///
/// The three styles share one set of header controls and differ only in how
/// those controls are arranged. The archive shelf does not read this value.
enum ClassicShelfHeaderStyle {
  minimal('minimal', '两行极简', '方案 A · 两行极简'),
  channel('channel', '轻频道三行', '方案 B · 轻频道三行'),
  pills('pills', '胶囊直达', '方案 C · 胶囊直达');

  const ClassicShelfHeaderStyle(this.storageValue, this.shortLabel, this.label);

  final String storageValue;
  final String shortLabel;
  final String label;

  static ClassicShelfHeaderStyle? tryParse(Object? value) => switch (value) {
    'minimal' => minimal,
    'channel' => channel,
    'pills' => pills,
    _ => null,
  };
}

/// Device-local classic shelf header preference.
///
/// Reads are non-destructive (invalid values stay untouched), a tap during a
/// delayed load wins, writes serialize, and one failed write does not poison
/// later selections. The caller still receives write errors so settings can
/// report and roll back the visible choice.
class ClassicShelfHeaderPreferences extends ChangeNotifier {
  ClassicShelfHeaderPreferences({
    Future<SharedPreferences> Function()? preferences,
  }) : _preferences = preferences ?? SharedPreferences.getInstance;

  static final instance = ClassicShelfHeaderPreferences();
  static const preferenceKey = 'classic_shelf_header_style';

  final Future<SharedPreferences> Function() _preferences;
  ClassicShelfHeaderStyle _value = ClassicShelfHeaderStyle.minimal;
  ClassicShelfHeaderStyle _saved = ClassicShelfHeaderStyle.minimal;
  int _revision = 0;
  Future<void>? _loading;
  Future<void>? _writes;

  ClassicShelfHeaderStyle get value => _value;

  Future<void> load() =>
      _loading ??= _load().whenComplete(() => _loading = null);

  Future<void> _load() async {
    final revision = _revision;
    try {
      await _writes;
      final prefs = await _preferences();
      final saved =
          ClassicShelfHeaderStyle.tryParse(prefs.get(preferenceKey)) ??
          ClassicShelfHeaderStyle.minimal;
      if (revision != _revision) return;
      if (saved != _value) {
        _value = saved;
        notifyListeners();
      }
      _saved = saved;
    } catch (_) {
      // Optional presentation preference: keep the session usable.
    }
  }

  Future<void> setStyle(ClassicShelfHeaderStyle style) {
    final revision = ++_revision;
    if (_value != style) {
      _value = style;
      notifyListeners();
    }
    final write = () async {
      final pending = _writes;
      if (pending != null) await pending;
      final prefs = await _preferences();
      if (!await prefs.setString(preferenceKey, style.storageValue)) {
        throw StateError('Could not save classic shelf header style');
      }
      _saved = style;
    }();
    _writes = write.catchError((Object _) {});
    // A failed write rolls the visible value back only when no newer choice
    // replaced it while the write was pending.
    return write.catchError((Object error, StackTrace stack) {
      if (_revision == revision && _value != _saved) {
        _value = _saved;
        notifyListeners();
      }
      Error.throwWithStackTrace(error, stack);
    });
  }

  Future<void> whenIdle() async => await _writes;

  @visibleForTesting
  void resetForTest() {
    _revision++;
    _value = ClassicShelfHeaderStyle.minimal;
    _saved = ClassicShelfHeaderStyle.minimal;
    _loading = null;
    _writes = null;
  }
}
