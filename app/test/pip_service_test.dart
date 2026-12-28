import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/pip_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('app/pip-test');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late PipService service;

  setUp(() {
    service = PipService.forTesting(channel, isAndroid: () => true);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    service.disposeForTesting();
  });

  test(
    'update clamps the aspect ratio and forwards source rectangle',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });

      expect(
        await service.update(
          auto: true,
          width: 1,
          height: 1000,
          sourceRect: const Rect.fromLTRB(10, 20, 110, 220),
        ),
        isTrue,
      );
      expect(calls.single.method, 'update');
      expect(calls.single.arguments, {
        'auto': true,
        'width': 100,
        'height': 239,
        'sourceRect': {'left': 10, 'top': 20, 'right': 110, 'bottom': 220},
      });

      await service.update(auto: false, width: 1000, height: 1);
      expect(calls.last.arguments, {
        'auto': false,
        'width': 239,
        'height': 100,
      });
    },
  );

  test('supported capability is queried once', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'supported');
      return true;
    });

    expect(await service.supported(), isTrue);
    expect(await service.supported(), isTrue);
    expect(calls, 1);
  });

  test('display dimensions account for video rotation', () {
    expect(pipDisplayDimensions(1920, 1080, 90), (width: 1080, height: 1920));
    expect(pipDisplayDimensions(1920, 1080, 0), (width: 1920, height: 1080));
  });

  test('enter updates parameters before requesting native PiP', () async {
    final methods = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      return true;
    });

    expect(await service.enter(auto: false, width: 1920, height: 1080), isTrue);
    expect(methods, ['update', 'enter']);
  });

  test('changed callback updates the observable PiP state', () async {
    Future<void> sendChanged(bool value) async {
      ByteData? reply;
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(MethodCall('changed', value)),
        (response) => reply = response,
      );
      expect(reply, isNotNull);
      expect(codec.decodeEnvelope(reply!), isNull);
    }

    expect(service.inPictureInPicture.value, isFalse);
    await sendChanged(true);
    expect(service.inPictureInPicture.value, isTrue);
    await sendChanged(false);
    expect(service.inPictureInPicture.value, isFalse);
  });
}
