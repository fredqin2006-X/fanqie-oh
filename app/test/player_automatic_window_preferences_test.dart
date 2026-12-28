import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:fqapp/services/player_preferences.dart';

const _floatingKey = 'player_floating_window_enabled';
const _pipKey = 'player_picture_in_picture_auto_enter';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance =
        InMemorySharedPreferencesStore.empty();
  });

  test('legacy true values are ineffective and overwritten on disk', () async {
    SharedPreferences.setMockInitialValues({
      _floatingKey: true,
      _pipKey: true,
      'player_video_decoder': 'software',
    });
    expect(PlayerPreferences.floatingWindow, isFalse);
    expect(PlayerPreferences.pictureInPictureAutoEnter, isFalse);

    await PlayerPreferences.disableAutomaticWindows();
    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();
    expect(preferences.getBool(_floatingKey), isFalse);
    expect(preferences.getBool(_pipKey), isFalse);
    expect(preferences.getString('player_video_decoder'), 'software');
  });

  test('fresh installs and repeated cleanup remain disabled', () async {
    await PlayerPreferences.disableAutomaticWindows();
    await PlayerPreferences.disableAutomaticWindows();
    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();
    expect(preferences.getBool(_floatingKey), isFalse);
    expect(preferences.getBool(_pipKey), isFalse);
  });

  test(
    'restored old opt-ins never bypass the policy or skip cleanup',
    () async {
      await PlayerPreferences.disableAutomaticWindows();
      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool(_floatingKey, true);
      await preferences.setBool(_pipKey, true);
      expect(PlayerPreferences.floatingWindow, isFalse);
      expect(PlayerPreferences.pictureInPictureAutoEnter, isFalse);

      await PlayerPreferences.disableAutomaticWindows();
      await preferences.reload();
      expect(preferences.getBool(_floatingKey), isFalse);
      expect(preferences.getBool(_pipKey), isFalse);
    },
  );

  for (final throws in [false, true]) {
    test(
      'failed cleanup stays disabled and can retry (throws: $throws)',
      () async {
        final store = _FailingWrites(throws: throws);
        SharedPreferences.resetStatic();
        SharedPreferencesStorePlatform.instance = store;

        await expectLater(
          PlayerPreferences.disableAutomaticWindows(),
          throws ? throwsA(isA<PlatformException>()) : throwsStateError,
        );
        expect(
          store.writes,
          containsAll(['flutter.$_floatingKey', 'flutter.$_pipKey']),
        );
        expect(PlayerPreferences.floatingWindow, isFalse);
        expect(PlayerPreferences.pictureInPictureAutoEnter, isFalse);

        store.fail = false;
        await PlayerPreferences.disableAutomaticWindows();
        final preferences = await SharedPreferences.getInstance();
        await preferences.reload();
        expect(preferences.getBool(_floatingKey), isFalse);
        expect(preferences.getBool(_pipKey), isFalse);
      },
    );
  }
}

class _FailingWrites extends InMemorySharedPreferencesStore {
  _FailingWrites({required this.throws})
    : super.withData({'flutter.$_floatingKey': true, 'flutter.$_pipKey': true});

  final bool throws;
  bool fail = true;
  final writes = <String>[];

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writes.add(key);
    if (fail) {
      if (throws) throw PlatformException(code: 'preference-write-failed');
      return false;
    }
    return super.setValue(valueType, key, value);
  }
}
