import 'dart:io';

import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/windows_portable_profile.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Map<String, String> env;
  late String exe;

  setUp(() {
    root = Directory.systemTemp.createTempSync('portable 数据 # ');
    addTearDown(() => root.deleteSync(recursive: true));
    exe = p.join(root.path, 'versions', 'A', 'fqapp.exe');
    env = {
      'FQ_PORTABLE_SLOT': 'A',
      'FQ_PORTABLE_ROOT': root.path,
      'FQ_PORTABLE_READY': p.join(root.path, 'state', '0123-abcd.ready'),
      'TMP': p.join(root.path, 'profile', 'temp'),
      'TEMP': p.join(root.path, 'profile', 'temp'),
    };
  });

  WindowsPortableProfile open() => WindowsPortableProfile.open(env, exe);

  test(
    'missing launcher, escaped receipt, temp and wrong slot fail closed',
    () {
      for (final overrides in [
        {'FQ_PORTABLE_ROOT': ''},
        {'FQ_PORTABLE_READY': p.join(root.path, 'another.ready')},
        {'FQ_PORTABLE_SLOT': 'B'},
        {'FQ_PORTABLE_SLOT': '..'},
        {'TEMP': root.path},
        {'TMP': root.path},
      ]) {
        expect(
          () => WindowsPortableProfile.open({...env, ...overrides}, exe),
          throwsStateError,
        );
      }
      expect(root.listSync(), isEmpty);
    },
  );

  test('show no readiness until confirmation, never reuse a receipt', () {
    final profile = open();
    expect(profile.ready.existsSync(), isFalse);
    profile.confirm();
    profile.confirm();
    expect(profile.ready.readAsStringSync(), '$pid');
    expect(open, throwsStateError);
  });

  test('publish the pinned release only after a clean shutdown', () async {
    final profile = open();
    final request = File(p.join(root.path, 'state', 'request'));
    final digest = 'a' * 64;
    await expectLater(
      profile.prepareRestart(digest, () async {}),
      throwsStateError,
    );
    profile.confirm();
    final failed = await profile.prepareRestart(digest, () async {
      throw StateError('Hive flush failed');
    });
    await expectLater(failed(), throwsStateError);
    expect(request.existsSync(), isFalse);
    var closed = false;
    final finish = await profile.prepareRestart(digest, () async {
      expect(request.existsSync(), isFalse);
      closed = true;
    });
    expect(request.existsSync(), isFalse);
    await finish();
    expect(closed, isTrue);
    expect(request.readAsStringSync(), '$pid $digest');
  });

  test('A reads actual Hive records written by B after reopening', () async {
    addTearDown(Hive.close);
    for (final (step, slot) in ['A', 'B', 'A'].indexed) {
      env['FQ_PORTABLE_SLOT'] = slot;
      exe = p.join(root.path, 'versions', slot, 'fqapp.exe');
      Hive.init(open().hive);
      final shelf = await Hive.openBox<dynamic>('shelf');
      final history = await Hive.openBox<dynamic>('history');
      if (step == 0) {
        expect(shelf.isEmpty, isTrue);
        await shelf.put('book', 'book-1');
        await history.put('book-1', {'chapterId': '2', 'progress': 0.25});
      } else {
        expect(shelf.get('book'), 'book-1');
        if (slot == 'B') {
          expect(history.get('book-1')['chapterId'], '2');
          await history.put('book-1', {'chapterId': '3', 'progress': 0.75});
        } else {
          expect(history.get('book-1'), {'chapterId': '3', 'progress': 0.75});
        }
      }
      await Hive.close();
    }
    expect(File(p.join(open().hive, 'history.hive')).existsSync(), isTrue);
  });

  test('reject legacy migration sources without deleting anything', () {
    final profile = open();
    for (final filename in [
      p.join(profile.hive, '.migration-v1.json'),
      p.join(profile.hive, 'shelf_enc.hive'),
      p.join(profile.profile, 'documents', 'history.hive'),
      p.join(profile.profile, '.portable-format'),
    ]) {
      final source = File(filename)..writeAsStringSync('untouched');
      expect(open, throwsStateError);
      expect(source.readAsStringSync(), 'untouched');
      source.deleteSync();
    }
    File(
      p.join(profile.hive, 'shelf.hive'),
    ).writeAsStringSync('unknown format');
    expect(open, throwsStateError);
  });

  test('both slots use the same independent paths and preferences', () async {
    final first = open()..register();
    for (final dir in [
      await getApplicationDocumentsDirectory(),
      await getApplicationSupportDirectory(),
      await getApplicationCacheDirectory(),
      await getTemporaryDirectory(),
      (await getDownloadsDirectory())!,
    ]) {
      expect(p.isWithin(first.profile, dir.path), isTrue);
    }
    final prefs = await SharedPreferences.getInstance();
    expect(await prefs.setString('portable-test', 'seed'), isTrue);
    expect(
      File(
        p.join(first.profile, 'support', 'shared_preferences.json'),
      ).existsSync(),
      isTrue,
    );
    await SharedPreferencesAsync().setString('async-test', 'async');
    if (Platform.isWindows) {
      await FlutterSecureStoragePlatform.instance.write(
        key: 'portable-test',
        value: 'secure',
        options: const {},
      );
      expect(
        File(
          p.join(first.profile, 'support', 'flutter_secure_storage.dat'),
        ).existsSync(),
        isTrue,
      );
    }
    env['FQ_PORTABLE_SLOT'] = 'B';
    exe = p.join(root.path, 'versions', 'B', 'fqapp.exe');
    final second = open()..register();
    expect(second.hive, first.hive);
    expect(
      (await SharedPreferencesStorePlatform.instance
          .getAll())['flutter.portable-test'],
      'seed',
    );
    expect(await SharedPreferencesAsync().getString('async-test'), 'async');
    if (Platform.isWindows) {
      expect(
        await FlutterSecureStoragePlatform.instance.read(
          key: 'portable-test',
          options: const {},
        ),
        'secure',
      );
    }
  });
}
