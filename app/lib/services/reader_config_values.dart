import 'dart:convert';

import 'package:flutter/foundation.dart';

/// A JSON configuration object. Keys inside it follow the pinned reader spec;
/// physical preference keys belong to the owning store, never to individual UI.
@immutable
class ReaderConfigValues {
  const ReaderConfigValues([this.values = const {}]);

  final Map<String, dynamic> values;

  double number(String key, [double fallback = 0]) {
    final value = values[key];
    return value is num && value.isFinite ? value.toDouble() : fallback;
  }

  int integer(String key, [int fallback = 0]) =>
      number(key, fallback.toDouble()).round();
  bool flag(String key, [bool fallback = false]) =>
      values[key] is bool ? values[key] as bool : fallback;
  String text(String key, [String fallback = '']) =>
      values[key] is String ? values[key] as String : fallback;
  List<String> strings(String key, [List<String> fallback = const []]) =>
      values[key] is List
      ? (values[key] as List).whereType<String>().toList()
      : fallback;

  ReaderConfigValues update(Map<String, dynamic> changes) =>
      ReaderConfigValues(Map.unmodifiable({...values, ...changes}));

  ReaderConfigValues remove(Iterable<String> keys) {
    final removed = keys.toSet();
    if (removed.isEmpty || !values.keys.any(removed.contains)) return this;
    return ReaderConfigValues(
      Map.unmodifiable({
        for (final entry in values.entries)
          if (!removed.contains(entry.key)) entry.key: entry.value,
      }),
    );
  }

  Map<String, dynamic> toJson() => Map.of(values);

  factory ReaderConfigValues.fromJson(Object? raw) => ReaderConfigValues(
    raw is Map ? Map.unmodifiable(Map<String, dynamic>.from(raw)) : const {},
  );

  @override
  bool operator ==(Object other) =>
      other is ReaderConfigValues &&
      jsonEncode(values) == jsonEncode(other.values);

  @override
  int get hashCode => jsonEncode(values).hashCode;
}
