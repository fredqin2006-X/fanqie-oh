import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/services/desktop_window_geometry.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SavedWindowBounds & pure geometry resolution', () {
    test('round-trips valid bounds and rejects invalid / minimized coords', () {
      const valid = SavedWindowBounds(
        x: 120,
        y: 80,
        width: 1100,
        height: 740,
        maximized: true,
      );
      expect(SavedWindowBounds.tryDecode(valid.encode()), valid);
      expect(
        SavedWindowBounds.tryFromJson(const {
          'x': -32000,
          'y': -32000,
          'width': 160,
          'height': 160,
        }),
        isNull,
      );
      expect(
        SavedWindowBounds.tryFromJson(const {
          'x': 10,
          'y': 10,
          'width': 80,
          'height': 80,
        }),
        isNull,
      );
      expect(SavedWindowBounds.tryDecode('{invalid'), isNull);
    });

    test(
      'restores saved bounds on primary and negative secondary monitors',
      () {
        const primary = Rect.fromLTWH(0, 0, 1920, 1040);
        const leftMonitor = Rect.fromLTWH(-1920, 0, 1920, 1040);

        final onPrimary = resolveRestoredWindowBounds(
          saved: const SavedWindowBounds(
            x: 200,
            y: 120,
            width: 1120,
            height: 700,
          ),
          workAreas: const [primary, leftMonitor],
          primaryWorkArea: primary,
          defaultSize: normalDesktopDefaultSize(primary),
          minSize: normalDesktopMinSize(primary),
        );
        expect(onPrimary.rect, const Rect.fromLTWH(200, 120, 1120, 700));
        expect(onPrimary.maximized, isFalse);

        final onSecondary = resolveRestoredWindowBounds(
          saved: const SavedWindowBounds(
            x: -1600,
            y: 90,
            width: 1000,
            height: 680,
            maximized: true,
          ),
          workAreas: const [primary, leftMonitor],
          primaryWorkArea: primary,
          defaultSize: normalDesktopDefaultSize(primary),
          minSize: normalDesktopMinSize(primary),
        );
        expect(onSecondary.rect, const Rect.fromLTWH(-1600, 90, 1000, 680));
        expect(onSecondary.maximized, isTrue);
      },
    );

    test('falls back to centered primary when saved monitor was unplugged', () {
      const primary = Rect.fromLTWH(0, 0, 1920, 1040);
      final resolved = resolveRestoredWindowBounds(
        saved: const SavedWindowBounds(
          x: 2400,
          y: 100,
          width: 1100,
          height: 760,
        ),
        workAreas: const [primary],
        primaryWorkArea: primary,
        defaultSize: normalDesktopDefaultSize(primary),
        minSize: normalDesktopMinSize(primary),
      );
      expect(resolved.position, isNull);
      expect(resolved.size, const Size(1100, 760));
    });

    test(
      'clamps oversized and partially off-screen bounds inside work area',
      () {
        const primary = Rect.fromLTWH(0, 0, 1366, 728);
        final resolved = resolveRestoredWindowBounds(
          saved: const SavedWindowBounds(
            x: 1100,
            y: 500,
            width: 1600,
            height: 900,
          ),
          workAreas: const [primary],
          primaryWorkArea: primary,
          defaultSize: normalDesktopDefaultSize(primary),
          minSize: normalDesktopMinSize(primary),
        );
        expect(resolved.size, const Size(1366, 728));
        expect(resolved.position, const Offset(0, 0));
      },
    );

    test(
      'resolves mini-window defaults for portrait, landscape and reader',
      () {
        const primary = Rect.fromLTWH(0, 0, 1920, 1040);
        final portrait = resolveMiniWindowBounds(
          mode: DesktopMiniWindowMode.player,
          saved: null,
          workAreas: const [primary],
          primaryWorkArea: primary,
          aspectRatio: 9 / 16,
        );
        expect(portrait.width, lessThan(portrait.height));
        expect(portrait.right, closeTo(1920 - 24, 1));
        expect(portrait.bottom, closeTo(1040 - 24, 1));

        final landscape = resolveMiniWindowBounds(
          mode: DesktopMiniWindowMode.player,
          saved: null,
          workAreas: const [primary],
          primaryWorkArea: primary,
          aspectRatio: 16 / 9,
        );
        expect(landscape.width, greaterThan(landscape.height));
        expect(landscape.right, closeTo(1920 - 24, 1));

        final reader = resolveMiniWindowBounds(
          mode: DesktopMiniWindowMode.reader,
          saved: null,
          workAreas: const [primary],
          primaryWorkArea: primary,
        );
        expect(reader.size, const Size(380, 520));
        expect(reader.right, closeTo(1920 - 24, 1));
        expect(reader.bottom, closeTo(1040 - 24, 1));
      },
    );
  });

  group('DesktopPlatform window persistence & mini-window lifecycle', () {
    const windowChannel = MethodChannel('window_manager');
    const screenChannel = MethodChannel(
      'dev.leanflutter.plugins/screen_retriever',
    );

    late List<MethodCall> windowCalls;
    late Rect mockBounds;
    late bool mockMaximized;
    late bool mockMinimized;
    late bool mockFullScreen;
    late bool mockVisible;
    late bool mockAlwaysOnTop;
    late Size mockMinSize;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      SharedPreferences.setMockInitialValues({});
      DesktopPlatform.instance.resetWindowStateForTest();
      windowCalls = <MethodCall>[];
      mockBounds = const Rect.fromLTWH(100, 100, 1280, 800);
      mockMaximized = false;
      mockMinimized = false;
      mockFullScreen = false;
      mockVisible = true;
      mockAlwaysOnTop = false;
      mockMinSize = const Size(800, 440);

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(screenChannel, (call) async {
        final display = <String, dynamic>{
          'id': 'primary',
          'name': 'DISPLAY1',
          'size': <String, dynamic>{'width': 1920.0, 'height': 1080.0},
          'visiblePosition': <String, dynamic>{'dx': 0.0, 'dy': 0.0},
          'visibleSize': <String, dynamic>{'width': 1920.0, 'height': 1040.0},
          'scaleFactor': 1.0,
        };
        if (call.method == 'getPrimaryDisplay') return display;
        if (call.method == 'getAllDisplays') {
          return <String, dynamic>{
            'displays': <dynamic>[display],
          };
        }
        return null;
      });
      messenger.setMockMethodCallHandler(windowChannel, (call) async {
        windowCalls.add(call);
        final args = call.arguments is Map ? call.arguments as Map : const {};
        switch (call.method) {
          case 'isFullScreen':
            return mockFullScreen;
          case 'setFullScreen':
            mockFullScreen = args['isFullScreen'] == true;
            return true;
          case 'isMaximized':
            return mockMaximized;
          case 'maximize':
            mockMaximized = true;
            return true;
          case 'unmaximize':
            mockMaximized = false;
            return true;
          case 'isMinimized':
            return mockMinimized;
          case 'isVisible':
            return mockVisible;
          case 'isAlwaysOnTop':
            return mockAlwaysOnTop;
          case 'setAlwaysOnTop':
            mockAlwaysOnTop = args['isAlwaysOnTop'] == true;
            return true;
          case 'setMinimumSize':
            mockMinSize = Size(
              (args['width'] as num).toDouble(),
              (args['height'] as num).toDouble(),
            );
            return true;
          case 'getBounds':
            return <String, dynamic>{
              'x': mockBounds.left,
              'y': mockBounds.top,
              'width': mockBounds.width,
              'height': mockBounds.height,
            };
          case 'setBounds':
            mockBounds = Rect.fromLTWH(
              (args['x'] as num?)?.toDouble() ?? mockBounds.left,
              (args['y'] as num?)?.toDouble() ?? mockBounds.top,
              (args['width'] as num?)?.toDouble() ?? mockBounds.width,
              (args['height'] as num?)?.toDouble() ?? mockBounds.height,
            );
            return true;
          default:
            return true;
        }
      });
    });

    tearDown(() {
      DesktopPlatform.instance.resetWindowStateForTest();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(windowChannel, null);
      messenger.setMockMethodCallHandler(screenChannel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    test(
      'mini-window lowers minimum size before bounds, pins after bounds, and restores normal bounds on exit',
      () async {
        mockBounds = const Rect.fromLTWH(180, 90, 1180, 740);
        await DesktopPlatform.instance.enterMiniWindow(
          DesktopMiniWindowMode.player,
          aspectRatio: 9 / 16,
        );

        expect(
          DesktopPlatform.miniWindowMode.value,
          DesktopMiniWindowMode.player,
        );
        expect(DesktopPlatform.alwaysOnTop.value, isTrue);
        expect(mockAlwaysOnTop, isTrue);
        expect(mockMinSize, const Size(220, 220));
        expect(mockBounds.width, lessThan(400));

        // Ordering check: setMinimumSize -> setBounds -> setAlwaysOnTop(true)
        final minIdx = windowCalls.indexWhere(
          (c) => c.method == 'setMinimumSize',
        );
        final boundsIdx = windowCalls.indexWhere(
          (c) => c.method == 'setBounds',
        );
        final topIdx = windowCalls.indexWhere(
          (c) => c.method == 'setAlwaysOnTop',
        );
        expect(minIdx, lessThan(boundsIdx));
        expect(boundsIdx, lessThan(topIdx));

        // Simulate user dragging & resizing the mini-window.
        mockBounds = const Rect.fromLTWH(1420, 380, 320, 560);
        await DesktopPlatform.instance.exitMiniWindow();

        expect(
          DesktopPlatform.miniWindowMode.value,
          DesktopMiniWindowMode.none,
        );
        expect(DesktopPlatform.alwaysOnTop.value, isFalse);
        expect(mockAlwaysOnTop, isFalse);
        expect(mockMinSize, const Size(800, 440));
        expect(mockBounds, const Rect.fromLTWH(180, 90, 1180, 740));

        // Normal bounds were preserved and dragged mini bounds were persisted.
        final savedNormal = await DesktopWindowBoundsStore.instance
            .loadNormal();
        final savedMini = await DesktopWindowBoundsStore.instance.loadMini(
          DesktopMiniWindowMode.player,
        );
        expect(savedNormal?.rect, const Rect.fromLTWH(180, 90, 1180, 740));
        expect(savedMini?.rect, const Rect.fromLTWH(1420, 380, 320, 560));

        // Re-entering mini-window reuses the remembered dragged rect!
        await DesktopPlatform.instance.enterMiniWindow(
          DesktopMiniWindowMode.player,
          aspectRatio: 9 / 16,
        );
        expect(mockBounds, const Rect.fromLTWH(1420, 380, 320, 560));
      },
    );

    test(
      'entering reader mini-window from maximized restores maximized on exit',
      () async {
        await DesktopWindowBoundsStore.instance.saveNormal(
          const SavedWindowBounds(
            x: 150,
            y: 100,
            width: 1100,
            height: 700,
            maximized: true,
          ),
        );
        mockMaximized = true;
        mockBounds = const Rect.fromLTWH(0, 0, 1920, 1040);

        await DesktopPlatform.instance.enterMiniWindow(
          DesktopMiniWindowMode.reader,
        );
        expect(
          DesktopPlatform.miniWindowMode.value,
          DesktopMiniWindowMode.reader,
        );
        expect(mockMaximized, isFalse);
        expect(mockMinSize, const Size(280, 240));
        expect(mockBounds.size, const Size(380, 520));
        expect(mockAlwaysOnTop, isTrue);

        await DesktopPlatform.instance.exitMiniWindow();
        expect(
          DesktopPlatform.miniWindowMode.value,
          DesktopMiniWindowMode.none,
        );
        expect(mockAlwaysOnTop, isFalse);
        expect(mockMaximized, isTrue);
        expect(mockBounds, const Rect.fromLTWH(150, 100, 1100, 700));
      },
    );

    test('toggleAlwaysOnTop toggles native flag cleanly', () async {
      await DesktopPlatform.instance.enterMiniWindow(
        DesktopMiniWindowMode.reader,
      );
      expect(DesktopPlatform.alwaysOnTop.value, isTrue);
      await DesktopPlatform.instance.toggleAlwaysOnTop();
      expect(DesktopPlatform.alwaysOnTop.value, isFalse);
      expect(mockAlwaysOnTop, isFalse);
      await DesktopPlatform.instance.toggleAlwaysOnTop();
      expect(DesktopPlatform.alwaysOnTop.value, isTrue);
      expect(mockAlwaysOnTop, isTrue);
    });
  });
}
