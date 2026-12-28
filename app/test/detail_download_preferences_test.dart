import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/detail_download_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _ControlledPreferencesStore extends InMemorySharedPreferencesStore {
  _ControlledPreferencesStore([Map<String, Object>? initial])
    : super.withData(initial ?? <String, Object>{});

  int getAllCalls = 0;
  final List<bool> writtenValues = <bool>[];
  bool failReads = false;
  bool failNextWrite = false;
  Completer<void>? readStarted;
  Completer<void>? releaseRead;
  Completer<void>? firstWriteStarted;
  Completer<void>? releaseFirstWrite;
  int _writeCount = 0;

  @override
  Future<Map<String, Object>> getAll() async {
    getAllCalls++;
    if (readStarted != null && !readStarted!.isCompleted) {
      readStarted!.complete();
    }
    if (releaseRead != null) {
      await releaseRead!.future;
    }
    if (failReads) {
      throw StateError('storage read failure');
    }
    return super.getAll();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final call = ++_writeCount;
    if (call == 1) {
      if (firstWriteStarted != null && !firstWriteStarted!.isCompleted) {
        firstWriteStarted!.complete();
      }
      if (releaseFirstWrite != null) {
        await releaseFirstWrite!.future;
      }
    }
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('storage write failure');
    }
    if (key == 'flutter.${DetailDownloadPreferences.key}' && value is bool) {
      writtenValues.add(value);
    }
    return super.setValue(valueType, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DetailDownloadPreferences.instance.resetForTest();
  });

  tearDown(() {
    DetailDownloadPreferences.instance.resetForTest();
  });

  test('defaults to false when no preference is persisted', () async {
    expect(DetailDownloadPreferences.instance.includeIllustrations, isFalse);
    expect(await DetailDownloadPreferences.instance.load(), isFalse);
    expect(DetailDownloadPreferences.instance.includeIllustrations, isFalse);
  });

  test('loads persisted true choice from SharedPreferences', () async {
    SharedPreferences.setMockInitialValues({
      DetailDownloadPreferences.key: true,
    });
    expect(await DetailDownloadPreferences.instance.load(), isTrue);
    expect(DetailDownloadPreferences.instance.includeIllustrations, isTrue);
  });

  test('falls back to false when stored value has unexpected type', () async {
    SharedPreferences.setMockInitialValues({
      DetailDownloadPreferences.key: 'invalid',
    });
    expect(await DetailDownloadPreferences.instance.load(), isFalse);
    expect(DetailDownloadPreferences.instance.includeIllustrations, isFalse);
  });

  test('save persists across simulated restart', () async {
    expect(await DetailDownloadPreferences.instance.save(true), isTrue);
    expect(DetailDownloadPreferences.instance.includeIllustrations, isTrue);

    DetailDownloadPreferences.instance.resetForTest();
    expect(DetailDownloadPreferences.instance.includeIllustrations, isFalse);
    expect(await DetailDownloadPreferences.instance.load(), isTrue);

    expect(await DetailDownloadPreferences.instance.save(false), isTrue);
    DetailDownloadPreferences.instance.resetForTest();
    expect(await DetailDownloadPreferences.instance.load(), isFalse);
  });

  test('concurrent load calls coalesce into a single storage read', () async {
    final original = SharedPreferencesStorePlatform.instance;
    final store =
        _ControlledPreferencesStore({
            'flutter.${DetailDownloadPreferences.key}': true,
          })
          ..readStarted = Completer<void>()
          ..releaseRead = Completer<void>();
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() {
      if (!store.releaseRead!.isCompleted) store.releaseRead!.complete();
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = original;
    });

    final first = DetailDownloadPreferences.instance.load();
    await store.readStarted!.future;
    final second = DetailDownloadPreferences.instance.load();
    store.releaseRead!.complete();

    expect(await Future.wait([first, second]), [true, true]);
    expect(store.getAllCalls, 1);
  });

  test('save racing with load keeps the saved value', () async {
    final original = SharedPreferencesStorePlatform.instance;
    final store =
        _ControlledPreferencesStore({
            'flutter.${DetailDownloadPreferences.key}': false,
          })
          ..readStarted = Completer<void>()
          ..releaseRead = Completer<void>();
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() {
      if (!store.releaseRead!.isCompleted) store.releaseRead!.complete();
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = original;
    });

    final loading = DetailDownloadPreferences.instance.load();
    await store.readStarted!.future;
    final saving = DetailDownloadPreferences.instance.save(true);
    store.releaseRead!.complete();
    await Future.wait([loading, saving]);
    expect(DetailDownloadPreferences.instance.includeIllustrations, isTrue);

    DetailDownloadPreferences.instance.resetForTest();
    expect(await DetailDownloadPreferences.instance.load(), isTrue);
  });

  test('rapid sequential saves execute in strict order', () async {
    final original = SharedPreferencesStorePlatform.instance;
    final store = _ControlledPreferencesStore()
      ..firstWriteStarted = Completer<void>()
      ..releaseFirstWrite = Completer<void>();
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() {
      if (!store.releaseFirstWrite!.isCompleted) {
        store.releaseFirstWrite!.complete();
      }
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = original;
    });

    final first = DetailDownloadPreferences.instance.save(true);
    await store.firstWriteStarted!.future;
    final second = DetailDownloadPreferences.instance.save(false);
    await Future<void>.delayed(Duration.zero);
    expect(store.writtenValues, isEmpty);

    store.releaseFirstWrite!.complete();
    expect(await Future.wait([first, second]), [true, true]);
    expect(store.writtenValues, [true, false]);
    expect(DetailDownloadPreferences.instance.includeIllustrations, isFalse);

    DetailDownloadPreferences.instance.resetForTest();
    expect(await DetailDownloadPreferences.instance.load(), isFalse);
  });

  test('load failure falls back to false and retries after recovery', () async {
    final original = SharedPreferencesStorePlatform.instance;
    final store = _ControlledPreferencesStore({
      'flutter.${DetailDownloadPreferences.key}': true,
    })..failReads = true;
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = original;
    });

    expect(await DetailDownloadPreferences.instance.load(), isFalse);
    expect(DetailDownloadPreferences.instance.includeIllustrations, isFalse);

    store.failReads = false;
    expect(await DetailDownloadPreferences.instance.load(), isTrue);
    expect(DetailDownloadPreferences.instance.includeIllustrations, isTrue);
  });

  test(
    'save failure retains in-memory choice and does not poison subsequent writes',
    () async {
      final original = SharedPreferencesStorePlatform.instance;
      final store = _ControlledPreferencesStore()..failNextWrite = true;
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() {
        SharedPreferences.resetStatic();
        SharedPreferencesStorePlatform.instance = original;
      });

      expect(await DetailDownloadPreferences.instance.save(true), isFalse);
      expect(DetailDownloadPreferences.instance.includeIllustrations, isTrue);

      expect(await DetailDownloadPreferences.instance.save(false), isTrue);
      expect(DetailDownloadPreferences.instance.includeIllustrations, isFalse);
      expect(store.writtenValues, [false]);
    },
  );
}
