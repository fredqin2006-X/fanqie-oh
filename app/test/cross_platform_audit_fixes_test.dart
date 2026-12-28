import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/plugin_host_ffi.dart';

void main() {
  group('CachedAudioChapter.toSource', () {
    test('produces a valid file URI on the current platform', () {
      final path = Platform.isWindows
          ? r'C:\Users\tester\AppData\Local\fqapp\audio\chapter 1.m4a'
          : '/tmp/fqapp/audio/chapter 1.m4a';
      final chapter = CachedAudioChapter(
        bookId: 'book-1',
        itemId: 'item-1',
        toneId: 'tone-1',
        title: 'Chapter 1',
        index: 0,
        filePath: path,
        keyHex: '00112233445566778899aabbccddeeff',
        bytes: 1234,
        cachedAt: 1700000000000,
      );

      final source = chapter.toSource();
      if (Platform.isWindows) {
        expect(source.url, startsWith('file:///C:/'));
        expect(source.url, isNot(contains(r'\')));
        expect(Uri.parse(source.url).toFilePath(windows: true), path);
      } else {
        expect(source.url, 'file://$path');
      }
    });
  });

  group('PluginHostFfi.libraryCandidates', () {
    test('prefers bundle-relative path before bare filename on desktop', () {
      final macCandidates = PluginHostFfi.libraryCandidates(
        operatingSystem: 'macos',
        resolvedExecutable: '/Applications/fqapp.app/Contents/MacOS/fqapp',
      );
      expect(macCandidates, [
        '/Applications/fqapp.app/Contents/Frameworks/libfq_plugin_host.dylib',
        'libfq_plugin_host.dylib',
      ]);

      final linuxCandidates = PluginHostFfi.libraryCandidates(
        operatingSystem: 'linux',
        resolvedExecutable: '/opt/fqapp/fqapp',
      );
      expect(linuxCandidates, [
        '/opt/fqapp/lib/libfq_plugin_host.so',
        'libfq_plugin_host.so',
      ]);

      final winCandidates = PluginHostFfi.libraryCandidates(
        operatingSystem: 'windows',
        resolvedExecutable: 'C:/Program Files/fqapp/fqapp.exe',
      );
      expect(
        winCandidates.first.replaceAll(r'\', '/'),
        'C:/Program Files/fqapp/fq_plugin_host.dll',
      );
      expect(winCandidates.last, 'fq_plugin_host.dll');

      final androidCandidates = PluginHostFfi.libraryCandidates(
        operatingSystem: 'android',
        resolvedExecutable: '/data/app/fqapp',
      );
      expect(androidCandidates, ['libfq_plugin_host.so']);
    });
  });
}
