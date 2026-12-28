/// Seconds per page from slowest to fastest.
const List<int> readerAutoReadSpeedLevels = <int>[
  120,
  90,
  60,
  40,
  30,
  20,
  10,
  5,
  1,
];

/// Snaps older off-level values to the nearest level; ties use the faster one.
int readerAutoReadSnapSeconds(int seconds) {
  final clampedSeconds = seconds.clamp(
    readerAutoReadSpeedLevels.last,
    readerAutoReadSpeedLevels.first,
  );
  var nearest = readerAutoReadSpeedLevels.first;
  var distance = (clampedSeconds - nearest).abs();
  for (final level in readerAutoReadSpeedLevels.skip(1)) {
    final candidateDistance = (clampedSeconds - level).abs();
    if (candidateDistance <= distance) {
      nearest = level;
      distance = candidateDistance;
    }
  }
  return nearest;
}

/// Discrete slider position from slowest (0) to fastest (8).
double readerAutoReadSpeedPosition(int seconds) => readerAutoReadSpeedLevels
    .indexOf(readerAutoReadSnapSeconds(seconds))
    .toDouble();

/// Nearest discrete speed level for a slider [position].
int readerAutoReadSecondsAtPosition(double position) {
  if (position.isNaN) return 10;
  final index = position.clamp(0, readerAutoReadSpeedLevels.length - 1).round();
  return readerAutoReadSpeedLevels[index];
}
