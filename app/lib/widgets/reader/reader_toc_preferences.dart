import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// TOC presentation switches are global; chapter order belongs to the reader.
class ReaderTocPreferences extends ChangeNotifier {
  static final instance = ReaderTocPreferences();
  static const _replaceKey = 'reader_toc_use_replace';
  static const _wordCountKey = 'reader_toc_load_word_count';

  bool _useReplace = false;
  bool _loadWordCount = false;
  bool get useReplace => _useReplace;
  bool get loadWordCount => _loadWordCount;
  bool _loaded = false;
  Future<void>? _loading;
  Future<void> _writes = Future<void>.value();

  Future<void> load() async {
    if (_loaded) return;
    try {
      await (_loading ??= _read());
    } finally {
      _loading = null;
    }
  }

  Future<void> _read() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      _useReplace = preferences.getBool(_replaceKey) ?? false;
      _loadWordCount = preferences.getBool(_wordCountKey) ?? false;
      _loaded = true;
      notifyListeners();
    } catch (_) {
      // Fall back to defaults when SharedPreferences is unavailable.
    }
  }

  Future<void> setUseReplace(bool value) => _save(_replaceKey, value);
  Future<void> setLoadWordCount(bool value) => _save(_wordCountKey, value);

  Future<void> _save(String key, bool value) {
    final operation = _writes.then((_) async {
      await load();
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setBool(key, value)) {
        throw StateError('目录设置保存失败');
      }
      if (key == _replaceKey) {
        _useReplace = value;
      } else {
        _loadWordCount = value;
      }
      notifyListeners();
    });
    _writes = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }
}
