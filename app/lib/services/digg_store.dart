import 'package:hive_ce/hive.dart';

import '../models/media_item.dart';
import 'app_hive.dart';

class DiggStore {
  DiggStore._();

  static final DiggStore instance = DiggStore._();

  static const boxName = 'digg';
  static const _keyPrefix = 'digg_v1:';

  Box<dynamic>? _box;

  Box<dynamic>? get _openBox {
    final box = _box;
    return box != null && box.isOpen ? box : null;
  }

  static String keyOf(MediaItem item) =>
      '$_keyPrefix${item.kind}:${item.seriesId ?? item.id}';

  Future<void> init() async {
    if (_openBox != null) return;
    _box = await AppHive.openBox<dynamic>(Hive, boxName);
  }

  bool containsItem(MediaItem item) =>
      _openBox?.containsKey(keyOf(item)) ?? false;
}
