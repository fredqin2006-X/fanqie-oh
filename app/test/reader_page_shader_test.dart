import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_page_ripple.dart';

const _width = 120;
const _height = 216;

Future<ui.Image> _surface(ui.Paint paint) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(
    recorder,
  ).drawRect(const ui.Rect.fromLTWH(0, 0, _width * 1.0, _height * 1.0), paint);
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(_width, _height);
  } finally {
    picture.dispose();
  }
}

Future<Uint8List> _render(
  ReaderPageTurnStyle style,
  ui.Color paper, {
  double progress = .5,
  bool forward = true,
  ui.Color? next,
}) async {
  final program = await ReaderPageRipple.preload(style);
  final shader = program.fragmentShader();
  final outgoing = await _surface(ui.Paint()..color = paper);
  final incoming = await _surface(ui.Paint()..color = next ?? paper);
  try {
    shader
      ..setFloat(0, _width.toDouble())
      ..setFloat(1, _height.toDouble())
      ..setFloat(2, progress)
      ..setFloat(3, forward ? 1 : 0)
      ..setFloat(4, .3)
      ..setFloat(5, paper.r)
      ..setFloat(6, paper.g)
      ..setFloat(7, paper.b)
      ..setImageSampler(0, outgoing)
      ..setImageSampler(1, incoming);
    final image = await _surface(ui.Paint()..shader = shader);
    try {
      return (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    shader.dispose();
    incoming.dispose();
    outgoing.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'ink has the sharpest irregular edge, mist is softer and the wipe stays straight',
    () async {
      // Compare vertical variation on identical paper rather than pinning
      // individual noise samples to one renderer's floating point precision.
      Future<double> variation(ReaderPageTurnStyle style) async {
        final pixels = await _render(style, const ui.Color(0xfff4f4f4));
        var total = 0;
        const stride = _width * 4;
        for (int i = stride + 1; i < pixels.length; i += 4) {
          total += (pixels[i] - pixels[i - stride]).abs();
        }
        return total / (_width * (_height - 1));
      }

      final ink = await variation(ReaderPageTurnStyle.ink);
      final cloud = await variation(ReaderPageTurnStyle.cloud);
      final wipe = await variation(ReaderPageTurnStyle.softWipe);
      expect(wipe, lessThan(0.1));
      expect(cloud, greaterThan(wipe + 0.5));
      expect(ink, greaterThan(cloud));
    },
  );

  for (final style in ReaderPageTurnStyle.shaderStyles) {
    test(
      '${style.name} keeps resting pages and distant text unchanged',
      () async {
        const paper = ui.Color(0xff161616);
        const next = ui.Color(0xffeeeeee);
        final start = await _render(style, paper, progress: 0, next: next);
        final end = await _render(style, paper, progress: 1, next: next);
        final mid = await _render(style, paper, next: next);
        for (int y = 0; y < _height; y++) {
          final row = y * _width * 4;
          for (int x = 0; x < _width; x++) {
            final i = row + x * 4;
            if (start[i] != 22 || end[i] != 238 || mid[i + 3] != 255) {
              fail('Incorrect endpoint or alpha at ($x, $y)');
            }
          }
          expect(mid[row], 22);
          expect(mid[row + (_width - 1) * 4], 238);
        }
      },
    );
    for (final level in [24, 244]) {
      test(
        '${style.name} is visible on blank paper ($level) and mirrors on reverse',
        () async {
          final paper = ui.Color.fromARGB(255, level, level, level);
          final a = await _render(style, paper);
          final b = await _render(style, paper, forward: false);
          var changed = 0;
          var error = 0;
          for (int y = 0; y < _height; y++) {
            for (int x = 0; x < _width; x++) {
              final i = (y * _width + x) * 4 + 1;
              final reflected = (y * _width + _width - 1 - x) * 4 + 1;
              if ((a[i] - level).abs() >= 12) changed++;
              error += (a[i] - b[reflected]).abs();
            }
          }
          // A transition must also read on blank margins and between paragraphs.
          expect(changed, greaterThan(_width * _height * .045));
          expect(error / (_width * _height), lessThan(1));
        },
      );
    }
  }
}
