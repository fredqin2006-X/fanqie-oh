import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/fanqie_library_import.dart';
import 'package:fqapp/models/shelf_categories.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/sync/multi_device_sync_service.dart';
import 'package:fqapp/services/sync/sync_document.dart';
import 'package:fqapp/services/sync/sync_snapshot.dart';
import 'package:fqapp/widgets/shelf/shelf_group_strip.dart';

Map<String, dynamic> source(
  String resource,
  dynamic data, {
  String? folderId,
}) => {
  'resource': resource,
  'status': 'received',
  'folderId': ?folderId,
  'payload': {'code': 0, 'data': data},
};

const local = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const cloud = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Fanqie folders (issue #3)', () {
    test('shelf books keep the name of the folder they were filed in', () {
      final parser = FanqieLibraryImport();
      parser.addSource(
        source('shelf_list', {
          'book_list': [
            {'book_id': '101', 'book_type': 0},
            {'book_id': '102', 'book_type': 0, 'folder_id': '7'},
          ],
        }),
      );
      parser.addSource(
        source('folder_list', {
          'folder_list': [
            {'folder_id': '7', 'folder_name': '武侠'},
            {'folder_id': '8', 'name': '科幻'},
          ],
        }),
      );
      parser.addSource(
        source('folder_detail', {
          'book_list': [
            {'book_id': '103', 'book_type': 0},
          ],
        }, folderId: '8'),
      );
      parser.addSource(
        source('folder_detail', {
          'folder_name': 'My folder',
          'book_list': [
            {'book_id': '104', 'book_type': 0},
          ],
          'sub_folders': [
            {
              'folder_name': 'Nested',
              'book_list': [
                {'book_id': '105', 'book_type': 0},
              ],
            },
          ],
        }),
      );
      expect(parser.shelfIds, {'101', '102', '103', '104', '105'});
      expect(parser.shelfFolders, {
        '102': '武侠',
        '103': '科幻',
        '104': 'My folder',
        '105': 'Nested',
      });
    });

    test('deleted books and unnamed folders are not filed', () {
      final parser = FanqieLibraryImport();
      parser.addSource(
        source('folder_detail', {
          'book_list': [
            {'book_id': '201', 'book_type': 0},
            {'book_id': '202', 'book_type': 0, 'is_delete': true},
          ],
        }, folderId: '9'),
      );
      expect(parser.shelfIds, {'201'});
      expect(parser.shelfFolders, isEmpty);
    });
  });

  group('ShelfGroupStore.fileIntoNamedGroups', () {
    late Directory directory;
    final store = ShelfGroupStore.instance;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('fqapp-issue3-');
      Hive.init(directory.path);
      store.maxVisibleGroups = 100;
      store.maxGroupRecords = ShelfGroupStore.hardMaxGroupRecords;
      store.maxAssignments = ShelfGroupStore.hardMaxAssignments;
      store.writeOrganization = null;
      await store.init();
    });

    tearDown(() async {
      await store.whenIdle();
      await Hive.close().timeout(
        const Duration(seconds: 10),
        onTimeout: () => const <void>[],
      );
      try {
        await directory.delete(recursive: true);
      } catch (_) {}
    });

    test(
      'creates missing groups, reuses names and keeps user choices',
      () async {
        final existing = await store.addGroup('武侠');
        final mine = await store.addGroup('收藏');
        await store.assignKeys(['book:2'], mine);
        await store.assignKeys(['book:3'], ShelfCategory.unfiled);

        final result = await store.fileIntoNamedGroups({
          'book:1': '武侠',
          'book:2': '武侠',
          'book:3': '科幻',
          'book:4': '科幻',
          'local:5': '科幻',
        });

        expect(result, (groups: 1, assignments: 2));
        final scifi = store.groups.entries.singleWhere((e) => e.value == '科幻');
        expect(store.groupOfKey('book:1'), existing);
        expect(store.groupOfKey('book:2'), mine);
        expect(store.groupOfKey('book:3'), ShelfCategory.unfiled);
        expect(store.groupOfKey('book:4'), scifi.key);

        // Importing the same capture again changes nothing.
        expect(
          await store.fileIntoNamedGroups({'book:1': '武侠', 'book:4': '科幻'}),
          (groups: 0, assignments: 0),
        );
      },
    );
  });

  group('applyLocalPriority (issue #3)', () {
    test('local records supersede cloud edits and deletions', () {
      final remote = SyncDocument()
        ..change('s|book|1', {'v': 'cloud'}, actor: cloud, wall: 5000)
        ..change('s|book|2', {'v': 'cloud'}, actor: cloud, wall: 1)
        ..change('s|book|3', {'v': 'cloud-only'}, actor: cloud, wall: 5000);
      remote.change('s|book|2', null, actor: cloud, wall: 5000);
      final mine = SyncDocument()
        ..change('s|book|1', {'v': 'local'}, actor: local, wall: 100)
        ..change('s|book|2', {'v': 'local'}, actor: local, wall: 100);

      final merged = mine.copy()..merge(remote);
      expect(merged.visible['s|book|1'], {'v': 'cloud'});
      expect(merged.visible.containsKey('s|book|2'), isFalse);

      applyLocalPriority(
        merged,
        SyncSnapshot({
          's|book|1': {'v': 'local'},
          's|book|2': {'v': 'local'},
        }),
        actor: local,
        wall: 6000,
      );
      expect(merged.visible, {
        's|book|1': {'v': 'local'},
        's|book|2': {'v': 'local'},
        's|book|3': {'v': 'cloud-only'},
      });

      // Another device merging the result converges on the same view.
      final other = remote.copy()..merge(merged);
      expect(other.visible, merged.visible);
    });
  });

  testWidgets('group strip selects a group in one tap', (tester) async {
    final selected = <String>[];
    var managed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ShelfGroupStrip(
            selected: ShelfCategory.all,
            groups: const {'g1-a': '武侠'},
            counts: const {'g1-a': 2},
            totalCount: 5,
            unfiledCount: 3,
            onSelect: selected.add,
            onManage: () => managed++,
          ),
        ),
      ),
    );
    expect(find.text('全部 · 5'), findsOneWidget);
    expect(find.text('未分组 · 3'), findsOneWidget);
    await tester.tap(find.text('武侠 · 2'));
    await tester.tap(find.byKey(const Key('shelf-group-strip-manage')));
    expect(selected, ['g1-a']);
    expect(managed, 1);
  });
}
