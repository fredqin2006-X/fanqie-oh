part of 'reader_preferences.dart';

double? _number(SharedPreferences preferences, String key) {
  final value = preferences.get(key);
  return value is num && value.isFinite ? value.toDouble() : null;
}

bool? _boolean(SharedPreferences preferences, String key) {
  final value = preferences.get(key);
  return value is bool ? value : null;
}

/// 九宫格加载：无保存值时回落默认；旧单手开关开着且无九宫格时，
/// 迁移为单手九宫格（保持旧用户行为不变）。
List<ReaderTapZoneAction> _tapZones(SharedPreferences preferences) {
  final raw = preferences.getStringList(ReaderPreferences._tapZonesKey);
  if (raw == null) {
    if (_boolean(preferences, ReaderPreferences._tapLeftTurnsNextKey) == true) {
      return List<ReaderTapZoneAction>.of(oneHandReaderTapZones);
    }
    return List<ReaderTapZoneAction>.of(defaultReaderTapZones);
  }
  return normalizeReaderTapZones(raw);
}

String _string(SharedPreferences preferences, String key) {
  final value = preferences.get(key);
  return value is String ? value : '';
}

T _readerEnum<T extends Enum>(List<T> values, Object? raw, T fallback) =>
    values.where((value) => value.name == raw).firstOrNull ?? fallback;

ReaderConfigValues _readReaderStyle(String? raw) {
  if (raw == null) return const ReaderConfigValues();
  try {
    return ReaderConfigValues.fromJson(jsonDecode(raw));
  } catch (_) {
    return const ReaderConfigValues();
  }
}

Map<String, dynamic> _durableReaderStyle(ReaderConfigValues style) =>
    style.toJson()
      ..remove('titleFontFamily')
      ..remove('_removeSameTitle');

ReaderConfigValues _normalizeReaderStyle(ReaderConfigValues style) {
  final values = style.toJson();
  void bound(String key, double min, double max, {bool integer = true}) {
    if (!values.containsKey(key)) return;
    final raw = values[key];
    if (raw is! num || !raw.isFinite) {
      values.remove(key);
      return;
    }
    final next = raw.toDouble().clamp(min, max);
    values[key] = integer ? next.round() : next;
  }

  for (final key in [
    'paddingLeft',
    'paddingRight',
    'paddingBottom',
    'titleTopSpacing',
    'titleBottomSpacing',
    'titleLineSpacingExtra',
    'titleLineSpacingSub',
    'bgAlpha',
  ]) {
    bound(key, 0, 100);
  }
  bound('paddingTop', 0, 200);
  bound('titleBold', 0, 900);
  if (values['titleBold'] case final num weight when weight > 0) {
    values['titleBold'] = ((weight / 100).round() * 100).clamp(100, 900);
  }
  bound('titleSegType', 0, 4);
  bound('titleSegDistance', 1, 100);
  bound('titleSegScaling', .1, 2, integer: false);
  for (final suffix in ['', 'Night', 'EInk']) {
    bound('bgType$suffix', 0, 2);
  }
  if (values['paragraphIndent'] case final String indent) {
    values['paragraphIndent'] = '　' * indent.runes.length.clamp(0, 4);
  }
  return ReaderConfigValues(Map.unmodifiable(values));
}

ReaderPreferences _migrateReaderUnits(ReaderPreferences value) {
  if (value.style.flag('_unitsV1')) return value;
  final painter = TextPainter(
    text: TextSpan(
      text: '国',
      style: TextStyle(fontSize: value.fontSize),
    ),
    textDirection: TextDirection.ltr,
    textScaler: TextScaler.noScaling,
  )..layout();
  final glyphHeight = painter.height > 0 ? painter.height : value.fontSize;
  painter.dispose();
  return value.copyWith(
    letterSpacing: value.letterSpacing / value.fontSize.clamp(5, 50),
    paragraphSpacing: value.paragraphSpacing * 10 / glyphHeight,
    style: value.style.update({'_unitsV1': true}),
  );
}
