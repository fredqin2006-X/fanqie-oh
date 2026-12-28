import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/reader_content_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ReaderEpubLayoutPreferences', () {
    test('defaults to app typography instead of publisher layout', () async {
      final value = await ReaderEpubLayoutPreferences.load('book-1');
      expect(value.flag('publisher', true), isFalse);
      for (final key in const [
        'font',
        'size',
        'color',
        'decoration',
        'paragraph',
        'title',
        'initial',
      ]) {
        expect(value.flag(key, false), isTrue, reason: key);
      }
      expect(ReaderEpubLayoutPreferences.defaultFlag('publisher'), isFalse);
    });

    test('saves versioned explicit publisher choice', () async {
      final publisherFirst = ReaderEpubLayoutPreferences.defaults.update({
        'publisher': true,
        'size': false,
      });
      await ReaderEpubLayoutPreferences.save('book-1', publisherFirst);
      final sp = await SharedPreferences.getInstance();
      final stored = jsonDecode(
        sp.getString(ReaderEpubLayoutPreferences.key('book-1'))!,
      );
      expect(stored['version'], ReaderEpubLayoutPreferences.version);
      expect(stored['publisher'], isTrue);
      expect(stored['size'], isFalse);
      expect(stored['font'], isTrue);

      final loaded = await ReaderEpubLayoutPreferences.load('book-1');
      expect(loaded.flag('publisher', false), isTrue);
      expect(loaded.flag('size', true), isFalse);
      expect(loaded.flag('font', false), isTrue);
    });

    test(
      'migrates untouched legacy all-true config to app typography',
      () async {
        final sp = await SharedPreferences.getInstance();
        await sp.setString(
          ReaderEpubLayoutPreferences.key('legacy-book'),
          jsonEncode({
            for (final flag in ReaderEpubLayoutPreferences.flags) flag: true,
          }),
        );
        final loaded = await ReaderEpubLayoutPreferences.load('legacy-book');
        expect(loaded.flag('publisher', true), isFalse);
        expect(loaded.flag('size', false), isTrue);
      },
    );

    test('keeps a deliberate legacy mixed configuration', () async {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        ReaderEpubLayoutPreferences.key('mixed-book'),
        jsonEncode({
          for (final flag in ReaderEpubLayoutPreferences.flags)
            flag: flag == 'publisher' || flag == 'font',
        }),
      );
      final loaded = await ReaderEpubLayoutPreferences.load('mixed-book');
      expect(loaded.flag('publisher', false), isTrue);
      expect(loaded.flag('font', false), isTrue);
      expect(loaded.flag('size', true), isFalse);
    });

    test('reset restores app typography defaults', () async {
      await ReaderEpubLayoutPreferences.save(
        'book-1',
        ReaderEpubLayoutPreferences.defaults.update({'publisher': true}),
      );
      await ReaderEpubLayoutPreferences.reset('book-1');
      final loaded = await ReaderEpubLayoutPreferences.load('book-1');
      expect(loaded.flag('publisher', true), isFalse);
      expect(loaded.flag('font', false), isTrue);
    });
  });

  test(
    'reader_epub.js defaults to app typography and applies changes live',
    () {
      final js = File(
        'android/app/src/main/assets/reader_epub.js',
      ).readAsStringSync();
      // Publisher layout is opt-in: an empty features map must use app styles.
      expect(js, contains('publisher=f.publisher===true'));
      expect(
        js,
        contains('off = key => f.publisher !== true || f[key] === false'),
      );
      // Font face URLs include the selected font path to defeat stale caching.
      expect(js, contains("'/__reader_font/body?f='"));
      expect(js, contains("'/__reader_font/title?f='"));
      // Style-only reflows are debounced and skip waiting for images.
      expect(js, contains("if (reason !== 'style') await Promise.all"));
      expect(
        js,
        contains(
          'applyTimer=setTimeout(()=>{applyTimer=null;settle(savedOffset,\'style\');},24)',
        ),
      );
      expect(js, contains('if(options.doubleTap)clickTimer=setTimeout('));
      expect(js, contains("else clickAt(event,'tap');"));
    },
    skip: !File('android/app/src/main/assets/reader_epub.js').existsSync(),
  );
}
