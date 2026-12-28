import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reader_device.dart';

/// 只在短剧画面可见时申请方向。数字对应 ReaderDevicePlugin 的方向协议。
enum DramaOrientation {
  system('默认', null),
  auto('自动翻转', 6),
  upright('固定正向', 1),
  inverted('固定倒置', 4);

  const DramaOrientation(this.label, this.mode);
  final String label;
  final int? mode;

  static const _key = 'drama_portrait_orientation';
  static final current = ValueNotifier<DramaOrientation>(system);
  static bool get supported => ReaderDevice.supportsOrientation;

  static void load(SharedPreferences preferences) {
    final saved = preferences.get(_key);
    current.value = values.firstWhere(
      (option) => option.name == saved,
      orElse: () => system,
    );
  }

  Future<bool> save() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setString(_key, name)) return false;
      current.value = this;
      return true;
    } catch (_) {
      return false;
    }
  }
}
