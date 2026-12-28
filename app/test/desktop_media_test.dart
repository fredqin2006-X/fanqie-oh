import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/desktop_media.dart';

void main() {
  test('iOS media sessions open symbols from the process image', () {
    expect(desktopMediaLibraryPath(onIOS: true), isNull);
  });

  test('iOS media sessions never resolve a desktop library path', () {
    final previous = Directory.current;
    final sandbox = Directory.systemTemp.createTempSync('fqapp-media-ios-');
    addTearDown(() {
      Directory.current = previous;
      sandbox.deleteSync(recursive: true);
    });
    // The Windows fallback reads pubspec.yaml, so resolving a desktop path in
    // an app-bundle working directory throws PathNotFoundException.
    Directory.current = sandbox;
    expect(desktopMediaLibraryPath(onIOS: true), isNull);
  });

  test('desktop media sessions keep the imported core selection', () {
    expect(desktopMediaLibraryPath(onIOS: false), desktopCoreLibraryPath());
  });
}
