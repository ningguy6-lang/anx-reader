import 'package:flutter/gestures.dart';
import 'package:anx_reader/service/library_files.dart';

import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/shelf_folders.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/tag.dart';
import 'package:anx_reader/page/home_page/bookshelf_page.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/tags.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart' as paths;
import 'package:anx_reader/widgets/bookshelf/book_cover.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'shelf_folders_test.dart' show folderTestDb, readShelfBooks;

class _Books extends BookList {
  _Books(this.db);
  final Database db;
  @override
  Future<List<Book>> loadBooks() => readShelfBooks(db);
}

class _Tags extends TagList {
  @override
  Future<List<Tag>> build() async => [];
}

Finder key(String id) => find.byKey(ValueKey(id));

Finder previews(int folder) => find.descendant(
  of: key('folder-$folder'),
  matching: find.byType(BookCover),
);

Future<void> tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  late Database db;
  late ShelfFolders dao;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    db = await folderTestDb();
    dao = ShelfFolders(() async => db);
  });

  Future<void> show(
    WidgetTester tester, {
    double width = 720,
    double scale = 1,
  }) async {
    await tester.binding.setSurfaceSize(Size(width, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryFilesProvider.overrideWithValue(
            LibraryFiles(exists: (_) async => false),
          ),
          shelfFoldersProvider.overrideWithValue(dao),
          bookListProvider.overrideWith(() => _Books(db)),
          tagListProvider.overrideWith(_Tags.new),
        ],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: const BookshelfPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets(
    'cloud-only book uses its local cover inside a translucent frame',
    (tester) async {
      final previous = paths.documentPath;
      paths.documentPath = Directory.current.path;
      addTearDown(() => paths.documentPath = previous);
      const coverPath = 'assets/icon/anx-reader-512.png';
      await db.update('tb_books', {'cover_path': coverPath}, where: 'id = 1');
      final id = await dao.create(0, '预览', books: [1]);
      await show(tester);
      final thumbnail = previews(id);
      final book = tester.widget<BookCover>(thumbnail).book;
      expect(File(book.fileFullPath).existsSync(), isFalse);
      final boxes = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: key('folder-$id'),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((box) => box.decoration)
          .whereType<BoxDecoration>();
      final frame = boxes.singleWhere(
        (box) => box.border != null && box.color != null,
      );
      expect(frame.color!.a, inExclusiveRange(0, 1));
      final image =
          tester
                  .widget<Image>(
                    find.descendant(
                      of: thumbnail,
                      matching: find.byType(Image),
                    ),
                  )
                  .image
              as ResizeImage;
      expect(
        (image.imageProvider as FileImage).file.path,
        paths.getBasePath(coverPath),
      );
      expect(image.width, lessThan(512));
      expect(
        find.byIcon(Icons.cloud_download_outlined),
        findsOneWidget,
      ); // Only the loose book.
    },
  );

  testWidgets(
    'the shelf field and its AI shortcut select distinct search scopes',
    (tester) async {
      await show(tester, width: 360);
      await tap(tester, key('shelf-ai-settings'));
      expect(
        tester.widget<ChoiceChip>(key('search-settings')).selected,
        isTrue,
      );
      expect(find.byType(TextField), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(tester, find.text('搜索书籍、笔记或设置'));
      expect(tester.widget<ChoiceChip>(key('search-all')).selected, isTrue);
      expect(key('ai-find-settings'), findsOneWidget);
    },
  );

  testWidgets('folder uses a two-by-two cover preview aligned with the books', (
    tester,
  ) async {
    final id = await dao.create(0, '经典', books: [1]);
    for (var i = 4; i <= 7; i++) {
      final book = Book.mock().copyWith(
        id: i,
        groupId: id,
        title: 'Book $i',
        coverPath: 'cover/$i.png',
      );
      await db.insert('tb_books', {'id': i, ...book.toMap()});
    }
    await show(tester);
    final covers = previews(id);
    expect(covers, findsNWidgets(4));
    expect(find.text('5 本'), findsOneWidget);
    expect(
      tester.getSize(key('folder-$id')).width,
      tester.getSize(key('book-2')).width,
    );
    final rects = List.generate(4, (i) => tester.getRect(covers.at(i)));
    expect(rects[0].left, rects[2].left);
    expect(rects[0].top, rects[1].top);
    expect(rects[0].right, lessThan(rects[1].left));
    expect(rects[0].bottom, lessThan(rects[2].top));
    expect(rects[3].left, rects[1].left);
    expect(rects[3].top, rects[2].top);
    for (final cover in tester.widgetList<BookCover>(covers)) {
      expect(cover.cacheWidth, greaterThan(0));
    }
    await tap(tester, covers.first);
    expect(key('book-1'), findsOneWidget);
    expect(key('book-7'), findsOneWidget);
    expect(key('book-2'), findsNothing);
  });

  testWidgets(
    'create nested folders, move books in, jump directly and return',
    (tester) async {
      await show(tester);
      expect(find.text('已读完'), findsNothing);
      for (final name in ['历史', '中国史']) {
        await tap(tester, key('new-folder'));
        await tester.enterText(key('folder-name'), name);
        await tap(tester, find.text('保存'));
        expect(find.text(name), findsOneWidget);
      }
      expect(find.text('文件夹还是空的'), findsOneWidget);
      await tap(tester, find.text('从书架移入'));
      await tap(tester, key('pick-book-1'));
      await tap(tester, find.textContaining('移到这里'));
      expect(key('book-1'), findsOneWidget);
      expect(key('book-2'), findsNothing);
      await tap(tester, key('crumb-0'));
      expect(key('folder-1'), findsOneWidget);
      expect(key('folder-2'), findsNothing);
      expect(tester.widget<BookCover>(previews(1)).book.id, 1);
      expect(key('book-1'), findsNothing);
      expect(key('book-2'), findsOneWidget);
      await tap(tester, key('shelf-folders'));
      await tap(tester, key('expand-folder-1'));
      await tap(tester, key('pick-folder-2'));
      expect(key('book-1'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(key('folder-2'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(key('folder-1'), findsOneWidget);
    },
  );

  testWidgets('batch move, rename and dissolve from the folder menu', (
    tester,
  ) async {
    final id = await dao.create(0, 'History');
    await show(tester);
    expect(previews(id), findsNothing);
    expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
    await tap(tester, key('select-books'));
    await tap(tester, key('book-1'));
    await tap(tester, key('book-2'));
    await tap(tester, key('move-selection'));
    await tap(tester, key('pick-folder-$id'));
    await tap(tester, find.text('移到这里'));
    expect(find.text('2 本'), findsOneWidget);
    expect(previews(id), findsNWidgets(2));
    expect(key('book-1'), findsNothing);
    await tap(tester, key('folder-menu-$id'));
    await tap(tester, find.text('重命名'));
    await tester.enterText(key('folder-name'), '史书');
    await tap(tester, find.text('保存'));
    expect(find.text('史书'), findsOneWidget);
    await tap(tester, key('folder-menu-$id'));
    await tap(tester, find.text('解散'));
    await tap(tester, find.text('解散'));
    expect(key('folder-$id'), findsNothing);
    expect(key('book-1'), findsOneWidget);
    expect(key('book-2'), findsOneWidget);
  });

  testWidgets(
    'narrow screen with large text, filter finds nested book without flattening',
    (tester) async {
      const name = '一个很长很长的历史专题文件夹名称';
      final id = await dao.create(0, name, books: [1, 2]);
      await show(tester, width: 320, scale: 1.35);
      expect(previews(id), findsNWidgets(2));
      await tap(tester, key('shelf-filter'));
      await tap(tester, find.text('已读完'));
      await tap(tester, find.text('好'));
      expect(tester.widget<BookCover>(previews(id)).book.id, 1);
      expect(key('book-1'), findsNothing);
      expect(key('book-2'), findsNothing);
      await tap(tester, key('folder-$id'));
      expect(key('book-1'), findsOneWidget);
      await tap(tester, key('clear-filters'));
      expect(key('book-2'), findsOneWidget);
      await tap(tester, key('shelf-folders'));
      await tap(tester, key('pick-folder-0'));
      expect(previews(id), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'secondary click opens anchored book and folder actions, Esc cancels',
    (tester) async {
      final id = await dao.create(0, '分类');
      await show(tester, width: 640);
      for (final target in ['book-1', 'folder-$id']) {
        final position = tester.getCenter(key(target));
        final gesture = await tester.startGesture(
          position,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.text('移动到'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('移动到'), findsNothing);
      }
    },
  );
  testWidgets('move one cloud-only book from its long press menu', (
    tester,
  ) async {
    final id = await dao.create(0, '目标');
    await show(tester, width: 360);
    await tester.longPress(key('book-1'));
    await tester.pumpAndSettle();
    await tap(tester, find.text('移动到'));
    await tap(tester, key('pick-folder-$id'));
    await tap(tester, find.text('移到这里'));
    expect(key('book-1'), findsNothing);
    await tap(tester, key('folder-$id'));
    expect(key('book-1'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_download_outlined), findsOneWidget);
  });

  testWidgets('desktop drag into a folder, then back out via its breadcrumb', (
    tester,
  ) async {
    final id = await dao.create(0, 'History');
    await show(tester);
    Future<void> dragTo(Finder target) async {
      final start = tester.getCenter(key('book-1'));
      final end = tester.getCenter(target);
      final gesture = await tester.startGesture(start);
      await gesture.moveTo((start + end) / 2);
      await tester.pump();
      await gesture.moveTo(end);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
    }

    await dragTo(key('folder-$id'));
    expect(key('book-1'), findsNothing);
    expect(tester.widget<BookCover>(previews(id)).book.id, 1);
    await tap(tester, key('folder-$id'));
    expect(key('book-1'), findsOneWidget);
    await dragTo(key('crumb-0'));
    expect(key('book-1'), findsNothing);
    await tap(tester, key('crumb-0'));
    expect(previews(id), findsNothing);
    expect(key('book-1'), findsOneWidget);
  });

  testWidgets('move picker hides the entire source subtree', (tester) async {
    final a = await dao.create(0, 'A');
    final b = await dao.create(a, 'B');
    final c = await dao.create(0, 'C');
    await show(tester);
    await tap(tester, key('folder-menu-$a'));
    await tap(tester, find.text('移动到'));
    expect(key('pick-folder-$a'), findsNothing);
    expect(key('pick-folder-$b'), findsNothing);
    await tap(tester, key('pick-folder-$c'));
    await tap(tester, find.text('移到这里'));
    expect(key('folder-$a'), findsNothing);
    await tap(tester, key('folder-$c'));
    expect(key('folder-$a'), findsOneWidget);
  });
}
