import 'dart:io';

import 'package:flutter/services.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/services/cover_url_expiry.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';

import 'support/fakes.dart';
import 'support/flutter_test_compat.dart';

String _signedUrl(
  String path,
  DateTime expiresUtc, {
  String host = 'p3-reading-sign.fqnovelpic.com',
  String sig = 'sig',
}) {
  final secs = expiresUtc.toUtc().millisecondsSinceEpoch ~/ 1000;
  return 'https://$host/$path?x-expires=$secs&x-signature=$sig';
}

void main() {
  final now = DateTime.utc(2026, 12, 21, 12, 0, 0);

  group('cover_url_expiry', () {
    test('parseCoverUrlExpiry parses Unix seconds and milliseconds', () {
      final target = DateTime.utc(2027, 2, 1, 0, 0, 0);
      final secs = target.millisecondsSinceEpoch ~/ 1000;
      expect(
        parseCoverUrlExpiry(
          'https://p3-reading-sign.fqnovelpic.com/a.heic?x-expires=$secs',
        ),
        target,
      );
      expect(
        parseCoverUrlExpiry(
          'https://p3-reading-sign.fqnovelpic.com/a.heic?x-expires=${target.millisecondsSinceEpoch}',
        ),
        target,
      );
      expect(parseCoverUrlExpiry('https://example.com/plain.jpg'), isNull);
      expect(
        parseCoverUrlExpiry('https://example.com/a.jpg?x-expires=invalid'),
        isNull,
      );
      expect(
        parseCoverUrlExpiry('https://example.com/a.jpg?x-expires=0'),
        isNull,
      );
      expect(parseCoverUrlExpiry('/local/cover.png?x-expires=$secs'), isNull);
    });

    test('isCoverUrlExpiredOrExpiring respects default 7-day window', () {
      expect(
        isCoverUrlExpiredOrExpiring(
          _signedUrl('a.heic', now.subtract(const Duration(seconds: 1))),
          now: now,
        ),
        isTrue,
      );
      expect(
        isCoverUrlExpiredOrExpiring(
          _signedUrl('a.heic', now.add(const Duration(days: 7))),
          now: now,
        ),
        isTrue,
      );
      expect(
        isCoverUrlExpiredOrExpiring(
          _signedUrl('a.heic', now.add(const Duration(days: 7, seconds: 1))),
          now: now,
        ),
        isFalse,
      );
      expect(
        isCoverUrlExpiredOrExpiring('https://example.com/a.jpg', now: now),
        isFalse,
      );
    });

    test('shouldReplaceShelfCover refreshes expired covers and avoids churn', () {
      final expired = _signedUrl(
        'book/a.heic',
        now.subtract(const Duration(days: 1)),
      );
      final expiringSoon = _signedUrl(
        'book/a.heic',
        now.add(const Duration(days: 3)),
      );
      final validSameAssetA = _signedUrl(
        'book/a.heic',
        now.add(const Duration(days: 30)),
        sig: 'old',
      );
      final validSameAssetB = _signedUrl(
        'book/a.heic',
        now.add(const Duration(days: 60)),
        sig: 'new',
      );
      final validDifferentAsset = _signedUrl(
        'book/b.heic',
        now.add(const Duration(days: 60)),
      );

      // Empty current -> always fill; empty/identical incoming -> never write.
      expect(shouldReplaceShelfCover('', validSameAssetA, now: now), isTrue);
      expect(shouldReplaceShelfCover(validSameAssetA, '', now: now), isFalse);
      expect(
        shouldReplaceShelfCover(validSameAssetA, validSameAssetA, now: now),
        isFalse,
      );

      // Local file cover is never overwritten by remote URL.
      expect(
        shouldReplaceShelfCover(
          '/data/covers/custom.png',
          validSameAssetB,
          allowReplaceValid: true,
          now: now,
        ),
        isFalse,
      );

      // Expired or expiring cover is replaced even when allowReplaceValid is false.
      expect(
        shouldReplaceShelfCover(expired, validSameAssetB, now: now),
        isTrue,
      );
      expect(
        shouldReplaceShelfCover(expiringSoon, validSameAssetB, now: now),
        isTrue,
      );
      // Expiring cover is NOT replaced by an older/equal expiry.
      expect(
        shouldReplaceShelfCover(
          expiringSoon,
          _signedUrl('book/a.heic', now.add(const Duration(days: 2))),
          now: now,
        ),
        isFalse,
      );
      // Never downgrade a valid cover to an already-expired URL.
      expect(
        shouldReplaceShelfCover(
          validSameAssetA,
          expired,
          allowReplaceValid: true,
          now: now,
        ),
        isFalse,
      );

      // Valid >7d cover with identical host+path avoids PosterCache key churn.
      expect(
        shouldReplaceShelfCover(
          validSameAssetA,
          validSameAssetB,
          allowReplaceValid: true,
          now: now,
        ),
        isFalse,
      );

      // Different host/path only replaces when allowReplaceValid is true.
      expect(
        shouldReplaceShelfCover(
          validSameAssetA,
          validDifferentAsset,
          allowReplaceValid: false,
          now: now,
        ),
        isFalse,
      );
      expect(
        shouldReplaceShelfCover(
          validSameAssetA,
          validDifferentAsset,
          allowReplaceValid: true,
          now: now,
        ),
        isTrue,
      );

      // Unsigned URL can be upgraded when allowReplaceValid is true.
      expect(
        shouldReplaceShelfCover(
          'https://example.com/old.jpg',
          validDifferentAsset,
          allowReplaceValid: false,
          now: now,
        ),
        isFalse,
      );
      expect(
        shouldReplaceShelfCover(
          'https://example.com/old.jpg',
          validDifferentAsset,
          allowReplaceValid: true,
          now: now,
        ),
        isTrue,
      );
    });
  });

  group('ShelfStore cover refresh & DetailPage writeback', () {
    late Directory tempDir;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = await Directory.systemTemp.createTemp('fqapp_cover_refresh_');
      Hive.init(tempDir.path);
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
    });

    tearDown(() async {
      await Hive.close();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'backfillMetadata refreshes expired cover and protects user edits',
      () async {
        final expiredCover = _signedUrl(
          'book/100.heic',
          now.subtract(const Duration(days: 2)),
          sig: 'expired',
        );
        final freshCover = _signedUrl(
          'book/100.heic',
          now.add(const Duration(days: 60)),
          sig: 'fresh',
        );
        final alternateCover = _signedUrl(
          'book/100-new.heic',
          now.add(const Duration(days: 60)),
          sig: 'alt',
        );
        final item = MediaItem(
          id: '100',
          title: '测试书',
          cover: expiredCover,
          author: '作者',
          badge: '',
          ep: '',
          kind: 'book',
        );
        await ShelfStore.instance.add(item);

        // Expired cover refreshes even with default refreshCover: false.
        final refreshed = await ShelfStore.instance.backfillMetadata(
          item,
          cover: freshCover,
          now: now,
        );
        expect(refreshed, isTrue);
        expect(ShelfStore.instance.recordOf(item)!.item.cover, freshCover);

        // Fresh different asset updates when refreshCover: true.
        final updated = await ShelfStore.instance.backfillMetadata(
          item,
          cover: alternateCover,
          refreshCover: true,
          now: now,
        );
        expect(updated, isTrue);
        expect(ShelfStore.instance.recordOf(item)!.item.cover, alternateCover);

        // User manually edits cover -> protected against subsequent refreshes.
        const manualCover = 'https://user-custom.example/cover.png';
        final existing = ShelfStore.instance.recordOf(item)!;
        await ShelfStore.instance.updateRecord(
          existing.copyWith(
            item: MediaItem(
              id: item.id,
              title: item.title,
              cover: manualCover,
              author: item.author,
              badge: item.badge,
              ep: item.ep,
              kind: item.kind,
            ),
            editedFields: const {'cover'},
          ),
        );
        final blocked = await ShelfStore.instance.backfillMetadata(
          item,
          cover: _signedUrl(
            'book/override.heic',
            now.add(const Duration(days: 90)),
          ),
          refreshCover: true,
          now: now,
        );
        expect(blocked, isFalse);
        expect(ShelfStore.instance.recordOf(item)!.item.cover, manualCover);
      },
    );

    testWidgets(
      'DetailPage writes refreshed book and series covers back to ShelfStore',
      (tester) async {
        const nativeChannel = MethodChannel('fqapp/native_player');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(nativeChannel, (_) async => null);
        addTearDown(() async {
          await pumpReaderWidget(tester, const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 11));
          messenger.setMockMethodCallHandler(nativeChannel, null);
        });

        final expiredCover = _signedUrl(
          'book/7001.heic',
          DateTime.now().toUtc().subtract(const Duration(days: 10)),
          sig: 'old',
        );
        final freshCover = _signedUrl(
          'book/7001.heic',
          DateTime.now().toUtc().add(const Duration(days: 60)),
          sig: 'fresh',
        );
        final book = MediaItem(
          id: '7001',
          title: '详情回写测试',
          cover: expiredCover,
          author: '作者甲',
          badge: '',
          ep: '',
          kind: 'book',
        );
        await tester.runAsync(() => ShelfStore.instance.add(book));

        await pumpReaderWidget(
          tester,
          MaterialApp(
            home: DetailPage(
              item: book,
              readerStore: MemoryReaderStore(),
              detailLoader: (id, {String tab = '小说'}) async => {
                'data': {
                  'book_id': '7001',
                  'book_name': '详情回写测试',
                  'author': '作者甲',
                  'thumb_url': freshCover,
                  'serial_count': '120',
                },
              },
              directoryLoader: (id, {String tab = '小说'}) async => const [],
              extrasLoader: (_) async => const DetailExtras(),
            ),
          ),
        );
        await pumpReaderAndSettle(tester);

        expect(ShelfStore.instance.recordOf(book)!.item.cover, freshCover);

        // User-edited cover must not be overwritten by DetailPage.
        const userCover = 'https://custom.example/user-edited.jpg';
        await tester.runAsync(() async {
          final existing = ShelfStore.instance.recordOf(book)!;
          await ShelfStore.instance.updateRecord(
            existing.copyWith(
              item: MediaItem(
                id: book.id,
                title: book.title,
                cover: userCover,
                author: book.author,
                badge: book.badge,
                ep: book.ep,
                kind: book.kind,
              ),
              editedFields: const {'cover'},
            ),
          );
        });
        await pumpReaderWidget(tester, const SizedBox.shrink());
        await tester.pump();

        await pumpReaderWidget(
          tester,
          MaterialApp(
            home: DetailPage(
              item: ShelfStore.instance.recordOf(book)!.item,
              readerStore: MemoryReaderStore(),
              detailLoader: (id, {String tab = '小说'}) async => {
                'data': {
                  'book_id': '7001',
                  'book_name': '详情回写测试',
                  'author': '作者甲',
                  'thumb_url': _signedUrl(
                    'book/7001-v2.heic',
                    DateTime.now().toUtc().add(const Duration(days: 60)),
                  ),
                },
              },
              directoryLoader: (id, {String tab = '小说'}) async => const [],
              extrasLoader: (_) async => const DetailExtras(),
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        expect(ShelfStore.instance.recordOf(book)!.item.cover, userCover);

        // Series detail also writes back refreshed cover for shelved drama.
        final drama = MediaItem(
          id: '8001',
          title: '短剧封面测试',
          cover: _signedUrl(
            'drama/8001.heic',
            DateTime.now().toUtc().subtract(const Duration(days: 5)),
          ),
          author: '',
          badge: '',
          ep: '20',
          kind: 'video',
        );
        final freshSeriesCover = _signedUrl(
          'drama/8001.heic',
          DateTime.now().toUtc().add(const Duration(days: 60)),
          sig: 'series-fresh',
        );
        await tester.runAsync(() => ShelfStore.instance.add(drama));
        await pumpReaderWidget(tester, const SizedBox.shrink());
        await tester.pump();

        await pumpReaderWidget(
          tester,
          MaterialApp(
            home: DetailPage(
              item: drama,
              readerStore: MemoryReaderStore(),
              detailLoader: (id, {String tab = '小说'}) async => const {},
              directoryLoader: (id, {String tab = '小说'}) async => const [],
              extrasLoader: (_) async => const DetailExtras(),
              seriesLoader: (_) async => SeriesDetail(
                seriesId: '8001',
                title: '短剧封面测试',
                cover: freshSeriesCover,
                intro: '',
                episodeCount: 20,
                cast: const [],
              ),
            ),
          ),
        );
        await pumpReaderAndSettle(tester);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        expect(
          ShelfStore.instance.recordOf(drama)!.item.cover,
          freshSeriesCover,
        );
      },
    );
  });
}
