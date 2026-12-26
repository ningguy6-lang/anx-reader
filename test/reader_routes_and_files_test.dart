import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/service/notes/export_notes.dart';
import 'package:anx_reader/models/book_note.dart';
import 'package:flutter/services.dart';

import 'dart:io';
import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/reading_info.dart';
import 'package:anx_reader/enums/reading_info.dart';
import 'package:anx_reader/service/backup/schedule.dart';
import 'package:anx_reader/service/book_player/book_player_server.dart';
import 'package:anx_reader/service/library_files.dart';
import 'package:anx_reader/widgets/bookshelf/book_fields.dart';
import 'package:anx_reader/widgets/reading_page/reader_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shelf/shelf.dart' as shelf;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final code in ['zh', 'en', 'de', 'ar']) {
      await L10n.delegate.load(Locale(code));
    }
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
  });
  test(
    'a late selection or TTS callback cannot use a replacement reading route',
    () {
      final routes = ReaderRoutes();
      final a = routes.push(1);
      final lateA = a.capture();
      expect(lateA(), isTrue);
      final b = routes.push(2);
      final lateB = b.capture();
      expect(a.playerKey, isNot(b.playerKey));
      expect(a.pageKey, isNot(b.pageKey));
      expect(lateA(), isFalse);
      expect(routes.pop(b), isTrue);
      expect(lateB(), isFalse);
      expect(lateA(), isFalse);
      expect(a.capture()(), isTrue);
      final reopened = routes.push(1);
      expect(routes.pop(a), isFalse);
      expect(routes.current, same(reopened));
      expect(routes.pop(reopened), isTrue);
      expect(routes.current, isNull);
    },
  );
  test('note export needs no navigator and empty selections do not write to clipboard', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final copies = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copies.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final book = Book.mock();
    expect((await exportNotes(book, [], ExportType.copy)).copied, isFalse);
    expect(copies, isEmpty);
    final note = BookNote(
      bookId: book.id,
      content: 'quote',
      cfi: 'sample',
      chapter: 'chapter',
      type: 'highlight',
      color: 'abcdef',
      updateTime: DateTime(2026),
      readerNote: 'example',
    );
    expect((await exportNotes(book, [note], ExportType.copy)).copied, isTrue);
    expect(copies.single, contains('quote'));
    expect(copies.single, contains('example'));
  });
  test('appearance reserves each occupied edge once', () {
    const empty = ReadingInfoSectionModel(verticalMargin: 40);
    const header = ReadingInfoSectionModel(
      left: ReadingInfoEnum.chapterTitle,
      verticalMargin: 10,
      fontSize: 14,
    );
    expect(empty.reserve(0), 0);
    expect(header.reserve(0), 31);
    expect(header.reserve(90), 90);
  });
  test('isolated book server streams valid, suffix and full requests, reports unsatisfiable ranges and survives cancellation', () async {
    final dir = await Directory.systemTemp.createTemp('anx-range-');
    addTearDown(() => dir.delete(recursive: true));
    final book = await File('${dir.path}/file.pdf')
        .writeAsBytes(List.generate(1024 * 1024, (i) => i % 256));
    Future<shelf.Response> get([String? range]) => serveBookBytes(
      book,
      shelf.Request(
        'GET',
        Uri.parse('http://127.0.0.1/book/file.pdf'),
        headers: {if (range != null) 'Range': range},
      ),
    );
    var result = await get('bytes=254-257');
    expect(result.statusCode, 206);
    expect(result.headers['content-range'], 'bytes 254-257/1048576');
    expect(result.headers['content-type'], 'application/pdf');
    expect(await result.read().expand((part) => part).toList(), [
      254,
      255,
      0,
      1,
    ]);
    for (final range in [
      'bytes=-2',
      'bytes=1048574-',
      'bytes=1048574-9999999',
    ]) {
      result = await get(range);
      expect(result.contentLength, 2);
      expect(await result.read().expand((part) => part).toList(), [254, 255]);
    }
    for (final range in ['bytes=-0', 'bytes=8-7', 'bytes=1048576-']) {
      result = await get(range);
      expect(result.statusCode, 416);
      expect(result.headers['content-range'], 'bytes */1048576');
    }
    await (await get('bytes=0-')).read().first;
    for (final range in [null, 'bytes=1-2,3-4']) {
      result = await get(range);
      expect(result.statusCode, 200);
      expect(result.headers['accept-ranges'], 'bytes');
      expect(await result.read().fold<int>(0, (n, b) => n + b.length), 1048576);
    }
  });
  test(
    'new editions ignore cached status and late failures of the old file',
    () async {
      final old = Completer<bool>();
      var requests = 0;
      final files = LibraryFiles(
        exists: (_) => ++requests == 1 ? old.future : Future.value(true),
      );
      final failed = expectLater(
        files.local('file', edition: 'a'),
        throwsStateError,
      );
      expect(await files.local('file', edition: 'b'), isTrue);
      old.completeError(StateError('gone'));
      await failed;
      expect(await files.local('file', edition: 'b'), isTrue);
      expect(requests, 2);
    },
  );
  test('100/500/1000 bookshelf entries deduplicate in flight and on warm builds, with six concurrent lookups', () async {
    for (final count in [100, 500, 1000]) {
      var queries = 0, running = 0, peak = 0;
      final files = LibraryFiles(
        exists: (name) async {
          queries++;
          running++;
          if (running > peak) peak = running;
          await Future<void>.delayed(Duration.zero);
          running--;
          return true;
        },
      );
      Future<List<bool>> build() =>
          Future.wait(List.generate(count, (i) => files.local('$i')));
      await Future.wait([build(), build()]);
      expect(queries, count);
      await build();
      expect(queries, count);
      expect(peak, 6);
      files.invalidate('42');
      await build();
      expect(queries, count + 1);
    }
  });
  test(
    'storage list is immutable, sorted by size, and ignores symbolic links',
    () async {
      final dir = await Directory.systemTemp.createTemp('anx-storage-');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/small').writeAsString('1');
      await File('${dir.path}/big').writeAsString('123');
      if (!Platform.isWindows) await Link('${dir.path}/loop').create(dir.path);
      final items = await scanLibraryDirectory(dir);
      expect(items.map((e) => e.size), [3, 1]);
      expect(() => items.clear(), throwsUnsupportedError);
      expect(
        await scanLibraryDirectory(Directory('${dir.path}/absent')),
        isEmpty,
      );
    },
  );
  for (final channel in ['cloud', 'local']) {
    for (final close in [false, true]) {
      for (final edit in [false, true]) {
        testWidgets(
          '$channel triggers close=$close, edit=$edit coalesce and stay independent',
          (tester) async {
            final timing = BackupTiming(
              enabled: true,
              delay: edit ? 5 : -1,
              triggers: {if (close) BackupTrigger.closeBook},
            );
            var runs = 0;
            late BackupSchedule job;
            job = BackupSchedule(channel, timing, () {
              if (job.ready) {
                runs++;
                job.begin();
                job.finish(true);
              }
            }, clock: tester.binding.clock.now);
            addTearDown(job.dispose);
            job.activate(true);
            job.changed();
            job.changed();
            job.trigger(BackupTrigger.closeBook);
            job.trigger(BackupTrigger.closeBook);
            await tester.pump();
            expect(runs, close ? 1 : 0);
            await tester.pump(const Duration(minutes: 6));
            expect(runs, close || edit ? 1 : 0);
          },
        );
      }
    }
  }
  for (final code in ['zh', 'en', 'de', 'ar']) {
    testWidgets(
      'book details, controls and large type at 320 and 800 px in $code',
      (tester) async {
        final title = TextEditingController(), author = TextEditingController();
        addTearDown(title.dispose);
        addTearDown(author.dispose);
        for (final width in [320.0, 800.0]) {
          tester.view.physicalSize = Size(width, 640);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final book = Book.mock().copyWith(
            title: 'Long title 书名 ' * 10,
            author: '',
          );
          await tester.pumpWidget(
            MaterialApp(
              locale: Locale(code),
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: Scaffold(
                body: Builder(
                  builder: (context) {
                    final l = L10n.of(context);
                    return MediaQuery(
                      data: MediaQuery.of(context).copyWith(
                        textScaler: TextScaler.linear(width < 400 ? 1.8 : 1),
                      ),
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            ReaderActions([
                              for (final text in [
                                l.readerSettings,
                                l.menuAsk,
                                l.bookNotDownloaded,
                                l.voiceSettingsArea,
                                l.menuExtra,
                              ])
                                (ui.AnxGlyph.book, text, () {}),
                            ]),
                            BookFields(
                              book: book,
                              cover: const SizedBox(width: 160, height: 230),
                              editing: false,
                              enabled: true,
                              title: title,
                              author: author,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text(book.title), findsOneWidget);
          expect(find.byType(EditableText), findsNothing);
        }
      },
    );
  }
}
