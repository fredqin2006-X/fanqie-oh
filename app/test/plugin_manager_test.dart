import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/plugin_manager_page.dart';
import 'package:fqapp/services/plugin_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = PluginManager.instance;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    manager.resetForTest();
  });
  tearDown(manager.resetForTest);

  PluginInspection inspect(String path) => PluginInspection.fromNative({
    'ok': true,
    'wasmSize': 102400,
    'trustLevel': 'unsigned_third_party',
    'manifest': {
      'id': 'org.example.books',
      'name': '测试源',
      'version': File(path).readAsStringSync(),
      'author': 'test',
      'description': 'desc',
      'apiVersion': '1.0',
      'capabilities': ['discover', 'chapters', 'content'],
      'permissions': {
        'httpHosts': ['api.example.com'],
        'signedRequestHosts': ['signed.example.com'],
        'storage': true,
      },
    },
  });

  Future<Directory> temporaryDocs() async {
    final docs = await Directory.systemTemp.createTemp('fq_plugin_test_');
    addTearDown(() => docs.delete(recursive: true));
    manager.documentsDirOverride = () async => docs;
    return docs;
  }

  test(
    'ZIP import and upgrades preserve selection, enabled flag and storage',
    () async {
      final docs = await temporaryDocs();
      manager.inspectZipOverride = inspect;
      final zip = File(p.join(docs.path, 'example.zip'));
      await zip.writeAsString('1.0.0');
      final info = inspect(zip.path);
      expect(info.isOfficial, isFalse);
      expect(info.usesSignedRequests, isTrue);
      expect(info.signedRequestHosts, ['signed.example.com']);
      final installed = await manager.installZip(zip.path);
      await manager.setActiveSource(installed.id);
      final data = File(
        p.join(docs.path, 'plugin_isolated_storage', 'sample.json'),
      );
      await data.writeAsString('keep');
      await zip.writeAsString('2.0.0');
      await manager.installZip(zip.path);
      expect(manager.activePlugin?.version, '2.0.0');
      expect(manager.resolvePluginForItemSource('fanqie'), isNull);
      expect(
        manager.resolvePluginForItemSource(installed.id)?.version,
        '2.0.0',
      );
      await manager.setEnabled(installed.id, false);
      expect((await manager.installZip(zip.path)).enabled, isFalse);
      expect(manager.resolvePluginForItemSource(installed.id), isNull);
      expect(manager.usesCore(installed.id), isFalse);
      expect(await data.readAsString(), 'keep');
      await manager.uninstall(installed.id);
      expect(manager.plugins, isEmpty);
    },
  );

  test(
    'retire both official packages without touching other files or source data',
    () async {
      final docs = await temporaryDocs();
      final records = <Map<String, Object>>[];
      for (final id in [...legacyOfficialSources, 'org.example.books']) {
        final zip = File(p.join(docs.path, 'plugins', id, 'plugin.zip'));
        await zip.create(recursive: true);
        await zip.writeAsString('zip');
        records.add({
          'id': id,
          'name': id,
          'zipPath': zip.path,
          'version': '1.2.3',
          'publisher': id == 'org.example.books'
              ? 'unsigned'
              : 'official:org.fqapp',
          'trustLevel': id == 'org.example.books'
              ? 'unsigned_third_party'
              : 'official',
          'enabled': id != 'org.fqapp.short_drama_discover',
        });
      }
      final other = File(
        p.join(docs.path, 'plugins', 'org.fqapp.novel_official', 'keep'),
      );
      await other.writeAsString('other');
      SharedPreferences.setMockInitialValues({
        'fq_installed_plugins_v1': jsonEncode(records),
        'fq_active_book_source_id_v1': 'org.fqapp.novel_official',
        'fq_uninstalled_builtin_plugins_v1': ['org.fqapp.short_drama_discover'],
        'other': 'keep',
      });
      await manager.init();
      expect(manager.activeSourceId, isNull);
      expect(manager.plugins.single.id, 'org.example.books');
      for (final record in records) {
        expect(
          File(record['zipPath']! as String).existsSync(),
          record['id'] == 'org.example.books',
        );
      }
      expect(await other.readAsString(), 'other');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.get('fq_uninstalled_builtin_plugins_v1'), isNull);
      expect(prefs.get('other'), 'keep');
      await manager.setActiveSource('org.example.books');
      manager.resetForTest();
      manager.documentsDirOverride = () async => docs;
      await manager.init();
      expect(manager.plugins.single.id, 'org.example.books');
      expect(manager.activePlugin?.id, 'org.example.books');
    },
  );

  test('an unrelated publisher with a matching ID is not retired', () async {
    const id = 'org.fqapp.novel_official';
    SharedPreferences.setMockInitialValues({
      'fq_installed_plugins_v1': jsonEncode([
        {'id': id, 'publisher': 'unsigned', 'enabled': true},
      ]),
      'fq_active_book_source_id_v1': id,
    });
    await manager.init();
    expect(manager.activePlugin?.id, id);
    expect(manager.usesCore(id), isFalse);
  });

  testWidgets(
    'empty plugin manager offers ZIP import without a repair prompt',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: PluginManagerPage()));
      await tester.pumpAndSettle();
      expect(manager.plugins, isEmpty);
      expect(find.text('书源插件'), findsOneWidget);
      expect(find.text('导入 ZIP'), findsOneWidget);
      expect(find.text('恢复默认'), findsNothing);
      expect(find.text('插件商店'), findsNothing);
      expect(find.textContaining('默认书源无需插件'), findsOneWidget);
    },
  );
}
