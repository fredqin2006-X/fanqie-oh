import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/reader_history.dart';

import 'support/controlled_player.dart';

void main() {
  test(
    'reader skips queued duplicates only after a successful write',
    () async {
      final store = ControlledReaderStore()..failNextWrite = true;
      final history = ReaderHistory(store);
      Future<void> save(int time) => history.save({
        'id': 'novel',
        'kind': 'book',
        'chapterId': 'c5',
        'textOffset': 20,
        'time': time,
      }, skipUnchanged: true);
      await Future.wait([save(1), save(2), save(3)]);
      expect(store.writes.single['time'], 2);
      // An explicit settings commit may intentionally save the same location.
      await history.save({...store.writes.single, 'time': 3});
      expect(store.writes.last['time'], 3);
      store.entry = null;
      await save(4);
      expect(store.entry, isNull);
      await ReaderHistory(store).save(
        {...store.writes.last, 'time': 5},
        skipUnchanged: true,
        createHistory: true,
      );
      expect(store.entry?['time'], 5);
    },
  );

  test(
    'saving after a failed first insert retries the full novel record',
    () async {
      final store = ControlledReaderStore(
        entry: {
          'id': 'shared',
          'kind': 'audio',
          'chapterId': 'audio-chapter',
          'position': 45.0,
        },
      )..failNextWrite = true;
      final history = ReaderHistory(store);
      await history.save({
        'id': 'shared',
        'kind': 'book',
        'title': '小说',
        'chapterId': 'book-chapter',
        'episode': 0,
        'position': 0.0,
        'maxScroll': 1000.0,
        'progress': 0.0,
      }, createHistory: true);
      expect(store.entry?['kind'], 'audio');
      expect(store.entry?['position'], 45.0);
      await ReaderHistory(store).save({
        'id': 'shared',
        'kind': 'book',
        'title': '小说',
        'chapterId': 'book-chapter',
        'episode': 0,
        'position': 300.0,
        'maxScroll': 1000.0,
        'progress': 0.3,
      });
      final saved = await history.load('shared');
      expect(saved?['kind'], 'book');
      expect(saved?['title'], '小说');
      expect(saved?['chapterId'], 'book-chapter');
      expect(saved?['position'], 300.0);
    },
  );
}
