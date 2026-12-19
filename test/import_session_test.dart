import 'dart:async';
import 'dart:io';

import 'package:anx_reader/service/book_player/import_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late ImportFiles files;
  late File original;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('import-test-');
    files = ImportFiles();
    original = await File('${root.path}/book.epub').writeAsString('source');
  });
  tearDown(() async => root.delete(recursive: true));
  test('same basename simultaneous imports complete in reverse order, duplicate and late callbacks ignored', () async {
    final ready = <int, void Function(Metadata)>{};
    final urls = <int, String>{};
    final closed = <int>[];
    final started = Completer<void>();
    Future<String> load(int id) =>
        ImportSession.withCopy(original, root, (stage, work) async {
          await stage.writeAsString('edition-$id');
          final result = await ImportSession(files).inspect(
            stage,
            (url, success, fail) async {
              urls[id] = url;
              ready[id] = success;
              if (ready.length == 2) started.complete();
            },
            () async {
              closed.add(id);
            },
          );
          return result['title'] as String;
        });
    final a = load(1), b = load(2);
    await started.future;
    expect(urls[1], isNot(urls[2]));
    for (final id in [1, 2]) {
      expect(await files.lookup(urls[id]!)!.readAsString(), 'edition-$id');
    }
    ready[2]!({'title': 'second'});
    ready[2]!({'title': 'duplicate'});
    expect(await b, 'second');
    expect(files.lookup(urls[2]!), isNull);
    expect(files.lookup(urls[1]!), isNotNull);
    ready[2]!({'title': 'late'});
    ready[1]!({'title': 'first'});
    expect(await a, 'first');
    expect(closed, [2, 1]);
    expect(root.listSync(), hasLength(1));
    expect(await original.readAsString(), 'source');
  });
  test('timeout, startup failure and cancel all release only owned files and callbacks', () async {
    for (final reason in ['timeout', 'failure', 'cancel']) {
      late String key;
      late void Function(Metadata) lateReply;
      var disposed = 0;
      final req = ImportSession(
        files,
        timeout: const Duration(milliseconds: 20),
      );
      await expectLater(
        ImportSession.withCopy(original, root, (stage, dir) async {
          await File('${dir.path}/partial').writeAsString('partial');
          return req.inspect(
            stage,
            (url, success, fail) async {
              key = url;
              lateReply = success;
              if (reason == 'failure') throw StateError('start failed');
              if (reason == 'cancel') req.cancel();
            },
            () async {
              disposed++;
            },
          );
        }),
        reason == 'timeout'
            ? throwsA(isA<TimeoutException>())
            : throwsStateError,
      );
      lateReply({'title': 'late'});
      expect(files.lookup(key), isNull);
      expect(disposed, 1);
      expect(root.listSync(), hasLength(1));
      expect(await original.readAsString(), 'source');
    }
  });
}
