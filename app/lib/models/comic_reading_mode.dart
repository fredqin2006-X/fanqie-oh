enum ComicReadingMode {
  inherit('默认'),
  strip('条漫'),
  stripWithGaps('条漫（页间留白）'),
  pageLeftToRight('单页（从左到右）'),
  pageRightToLeft('单页（从右到左）'),
  pageVertical('单页（竖向）');

  const ComicReadingMode(this.label);

  final String label;

  bool get isPaged => switch (this) {
    pageLeftToRight || pageRightToLeft || pageVertical => true,
    _ => false,
  };

  double get pageGap => this == stripWithGaps ? 8 : 0;

  static ComicReadingMode? parse(Object? value) {
    for (final mode in values) {
      if (mode.name == value) return mode;
    }
    return null;
  }
}
