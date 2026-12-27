import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/font_model.dart';
import 'package:anx_reader/page/settings_page/subpage/font_manager.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/font_list.dart';
import 'package:anx_reader/service/book_player/book_player_server.dart';
import 'package:anx_reader/service/font.dart';
import 'package:anx_reader/utils/color_scheme.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart' as paths;
import 'package:anx_reader/utils/webView/generate_url.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LocalHttp extends HttpOverrides {}

class _Books extends BookList {
  @override
  Future<List<Book>> loadBooks() async => [
    Book.mock().copyWith(id: 41, title: '长安', author: '甲', filePath: 'a.epub'),
    Book.mock().copyWith(id: 42, title: '洛阳', author: '乙', filePath: 'b.epub'),
    Book.mock().copyWith(id: 43, title: '固定版式', filePath: 'c.pdf'),
  ];
}

class _Fonts extends FontList {
  _Fonts(this.face);
  final FontModel face;

  @override
  Future<List<FontModel>> loadFonts() async => [FontModel.system, face];
}

class _Picker extends FilePicker {
  FilePickerResult? selection;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    expect(type, FileType.custom);
    expect(allowedExtensions, ['ttf', 'otf']);
    expect(allowMultiple, isTrue);
    return selection;
  }
}

final _regular = File('assets/fonts/SourceHanSerifSC-Regular.otf');
final _bold = File('assets/fonts/SourceHanSerifSC-Bold.otf');
PlatformFile _picked(File file, [String name = '自定义.otf']) =>
    PlatformFile(name: name, path: file.absolute.path, size: file.lengthSync());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Picker picker;
  final oldPath = paths.documentPath;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('anx-fonts-');
    paths.documentPath = root.path;
    await Prefs().initPrefs();
    await Prefs().restoreAppFont();
    picker = _Picker();
    FilePicker.platform = picker;
  });
  tearDown(() async {
    paths.documentPath = oldPath;
    await root.delete(recursive: true);
  });

  test('picker cancel, two same-name OTFs, duplicate bytes, invalid files and partial imports', () async {
    expect(await FontLibrary.pick(), isNull);
    final bad = File('${root.path}/corrupt.ttf')
      ..writeAsBytesSync([0, 1, 2, 3]);
    picker.selection = FilePickerResult([
      _picked(_regular),
      _picked(_bold),
      _picked(_regular, 'duplicate.otf'),
      _picked(bad, 'corrupt.ttf'),
      _picked(_regular, 'wrong.txt'),
    ]);
    final result = (await FontLibrary.pick())!;
    expect(result.added, 2);
    expect(result.fonts, hasLength(2));
    expect(result.failures, hasLength(2));
    expect(result.fonts[0].name, isNot(result.fonts[1].name));
    expect(
      await FontLibrary.fileOf(result.fonts.first).readAsBytes(),
      await _regular.readAsBytes(),
    );
    expect(
      await FontLibrary.fileOf(result.fonts.last).readAsBytes(),
      await _bold.readAsBytes(),
    );
    expect(bad.existsSync(), isTrue);
    expect(paths.getFontDir().listSync(), hasLength(2));
    await bad.copy('${paths.getFontDir().path}/corrupt.ttf');
    expect(await FontLibrary.list(), unorderedEquals(result.fonts));
    expect(FontModel.fromJson(result.fonts.first.toJson()), result.fonts.first);
    expect(
      () => FontModel.local('invalid', '../file.ttf'),
      throwsFormatException,
    );
  });

  final flutterRoot =
      Platform.environment['FLUTTER_ROOT'] ?? '.fvm/flutter_sdk';
  final ttf = File(
    '$flutterRoot/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
  );
  test(
    'TTF import accepts data without a source path and registers in Flutter',
    () async {
      final data = await ttf.readAsBytes();
      final imported = await FontLibrary.importFiles([
        PlatformFile(name: 'Roboto.TTF', size: data.length, bytes: data),
      ]);
      expect(imported.failures, isEmpty);
      final face = imported.fonts.single;
      expect(face.path, endsWith('.ttf'));
      expect(face.label, contains('Roboto'));
      await Prefs().setFontFor(FontScope.app, face);
      expect(Prefs().appFont, face);
    },
    skip: !ttf.existsSync(),
  );

  test('reading overrides are independent of the UI and survive restart; removal falls back', () async {
    final faces = (await FontLibrary.importFiles([
      _picked(_regular),
      _picked(_bold),
    ])).fonts;
    final prefs = Prefs();
    expect(prefs.readingFontFor(1), FontModel.automatic);
    final revision = prefs.readingFontRevision.value;
    await prefs.setFontFor(FontScope.app, faces.last);
    expect(prefs.readingFontRevision.value, revision);
    expect(prefs.readingFontFor(1), FontModel.automatic);
    await prefs.setFontFor(FontScope.reading, faces.first);
    await prefs.setFontFor(FontScope.book, faces.last, bookId: 1);
    await prefs.setFontFor(FontScope.book, FontModel.book, bookId: 3);
    await prefs.setFontFor(FontScope.book, FontModel.system, bookId: 4);
    expect(prefs.readingFontFor(1), faces.last);
    expect(prefs.readingFontFor(2), faces.first);
    expect(prefs.readingFontFor(3), FontModel.book);
    expect(prefs.readingFontFor(4), FontModel.system);
    final snapshot = {
      for (final k in prefs.prefs.getKeys()) k: prefs.prefs.get(k)!,
    };
    expect(snapshot.toString(), isNot(contains('127.0.0.1')));
    expect(snapshot.toString(), isNot(contains(root.path)));
    await prefs.setFontFor(FontScope.app, null);
    SharedPreferences.setMockInitialValues(snapshot);
    await prefs.initPrefs();
    await prefs.restoreAppFont();
    expect(prefs.appFont, faces.last);
    expect(prefs.readingFontFor(1), faces.last);
    await prefs.setFontFor(FontScope.book, null, bookId: 1);
    expect(prefs.readingFontFor(1), faces.first);
    await prefs.setFontFor(FontScope.book, faces.last, bookId: 1);
    await FontLibrary.fileOf(faces.last).delete();
    await prefs.restoreAppFont();
    expect(prefs.appFont, isNull);
    expect(prefs.readingFontFor(1), faces.first);
    await prefs.forgetFont(faces.last.path);
    expect(prefs.prefs.containsKey('readingFont.book.1'), isFalse);
    await prefs.forgetFont(faces.first.path);
    expect(prefs.readingFontFor(1), FontModel.automatic);
    expect(prefs.readingFontFor(4), FontModel.system);
    await expectLater(
      prefs.setFontFor(FontScope.book, faces.first),
      throwsArgumentError,
    );
  });

  test('real loopback server delivers an escaped font name, per-book WebView uses the right face', () async {
    final dir = paths.getFontDir()..createSync();
    const name = "本机 O'Brien #1 %.otf";
    final file = await _regular.copy('${dir.path}/$name');
    final font = (await FontLibrary.list()).single;
    final prefs = Prefs();
    await prefs.setFontFor(FontScope.reading, FontModel.system);
    await prefs.setFontFor(FontScope.book, font, bookId: 45);
    await Server().start();
    addTearDown(Server().stop);
    Map<String, dynamic> style(int id) => jsonDecode(
      Uri.parse(generateUrl('http://127.0.0.1/book/fixture', '', bookId: id))
          .queryParameters['style']!,
    );
    expect(style(12)['fontName'], 'system');
    expect(style(12)['fontPath'], '');
    final data = style(45);
    expect(data['fontName'], font.name);
    expect(data['fontPath'], font.readerPath);
    expect(font.readerPath, isNot(contains("'")));
    await HttpOverrides.runWithHttpOverrides(() async {
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(font.readerPath));
        final response = await req.close();
        expect(response.statusCode, 200);
        expect(response.headers.contentType!.mimeType, 'font/otf');
        expect(
          await response.fold<int>(0, (sum, bytes) => sum + bytes.length),
          await file.length(),
        );
      } finally {
        client.close(force: true);
      }
    }, _LocalHttp());
    await prefs.setFontFor(FontScope.book, null, bookId: 45);
    expect(style(45)['fontName'], 'system');
    await prefs.setFontFor(FontScope.reading, FontModel.automatic);
    await prefs.setFontFor(FontScope.book, FontModel.book, bookId: 45);
    await prefs.initPrefs();
    expect(style(12)['fontName'], 'auto');
    expect(style(12)['fontPath'], '');
    expect(style(45)['fontName'], 'book');
    expect(style(45)['fontPath'], '');
  });

  testWidgets(
    'import from an open book requires explicit use and never overwrites the source',
    (tester) async {
      picker.selection = FilePickerResult([_picked(_bold)]);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: FontManagerPage(
              book: Book.mock().copyWith(
                id: 42,
                title: '本书',
                filePath: 'novel.epub',
              ),
            ),
          ),
        ),
      );
      Future<void> until(bool Function() ready) async {
        for (var i = 0; i < 100 && !ready(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump(const Duration(milliseconds: 60));
        }
        expect(ready(), isTrue);
      }

      await until(
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('font-import')));
      await until(() => find.text('仅用于本书').evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 400));
      expect(Prefs().bookFont(42), isNull);
      await tester.tap(find.text('仅用于本书'));
      await until(() => Prefs().bookFont(42) != null);
      await tester.pump(const Duration(milliseconds: 400));
      await until(
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      final face = Prefs().bookFont(42)!;
      expect(Prefs().font, FontModel.automatic);
      expect(Prefs().appFont, isNull);
      expect(FontLibrary.fileOf(face).existsSync(), isTrue);
      await tester.enterText(find.byType(TextField), face.label);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('删除字体'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await until(() => Prefs().prefs.getString('readingFont.book.42') == null);
      await until(
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      expect(FontLibrary.fileOf(face).existsSync(), isFalse);
      expect(_bold.existsSync(), isTrue);
      expect(Prefs().readingFontFor(42), FontModel.automatic);
    },
  );

  testWidgets(
    'manager selects a book, changes the UI separately and resets a single override',
    (tester) async {
      final font = (await tester.runAsync(() async {
        final result = await FontLibrary.importFiles([_picked(_regular)]);
        final face = result.fonts.single;
        await FontLibrary.load(face);
        return face;
      }))!;
      tester.view.physicalSize = const Size(360, 770);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            bookListProvider.overrideWith(_Books.new),
            fontListProvider.overrideWith(() => _Fonts(font)),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const FontManagerPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      Finder choice(String path) => find.byKey(ValueKey('font-choice-$path'));
      await tap(choice('book'));
      expect(Prefs().font, FontModel.book);
      await tap(choice('auto'));
      expect(Prefs().font, FontModel.automatic);
      await tap(choice('system'));
      expect(Prefs().font, FontModel.system);
      await tap(find.text('单本阅读'));
      await tester.enterText(find.byType(TextField).last, '乙');
      await tester.pumpAndSettle();
      expect(find.text('长安'), findsNothing);
      await tap(find.text('洛阳'));
      await tap(choice(font.path));
      expect(Prefs().readingFontFor(42), font);
      expect(Prefs().readingFontFor(41), FontModel.system);
      await tap(find.text('应用界面'));
      await tap(choice(font.path));
      expect(Prefs().appFont, font);
      final context = tester.element(find.byType(FontManagerPage));
      for (final tone in Brightness.values) {
        final theme = colorSchema(Prefs(), context, tone);
        expect(theme.textTheme.bodyMedium!.fontFamily, font.name);
        expect(theme.primaryTextTheme.titleLarge!.fontFamily, font.name);
      }
      await tap(find.text('单本阅读'));
      await tap(choice('inherit'));
      expect(Prefs().readingFontFor(42), FontModel.system);
      expect(Prefs().appFont, font);
      await tap(find.text('应用界面'));
      await tap(choice('system'));
      expect(Prefs().appFont, isNull);
      expect(tester.takeException(), isNull);
    },
  );
}
