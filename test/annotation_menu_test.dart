import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/book_note.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart' show navigatorKey;
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/models/book_note.dart';
import 'package:anx_reader/widgets/context_menu/context_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iconsx_plus/iconsx_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Notes extends BookNoteDao {
  BookNote row = BookNote(
    id: 41,
    bookId: 2,
    cfi: 'range',
    content: 'Book A',
    chapter: 'c',
    type: 'highlight',
    color: '66CCFF',
    readerNote: 'old',
    createTime: DateTime(2020),
    updateTime: DateTime(2021),
  );
  bool fail = false;
  int writes = 0;
  @override
  Future<BookNote> commit(
    BookNote original, {
    String? color,
    String? type,
    String? thought,
    String? content,
    bool onlyIfMissing = false,
  }) async {
    if (fail) throw StateError('zero rows');
    expect(original.id, 41);
    writes++;
    return row = BookNote.fromDb({
      ...row.toMap(),
      if (color != null) 'color': color,
      if (type != null) 'type': type,
      if (thought != null) 'reader_note': thought,
    });
  }
}

void main() {
  late _Notes store;
  int closed = 0;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final language in ['zh', 'ar', 'de']) {
      await L10n.delegate.load(Locale(language));
    }
  });
  Future<void> show(
    WidgetTester tester, {
    double width = 800,
    String language = "zh",
    bool labels = true,
    bool pdf = false,
    ReaderHandle? handle,
  }) async {
    closed = 0;
    SharedPreferences.setMockInitialValues({'showActionLabels': labels});
    await Prefs().initPrefs();
    store = _Notes();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        locale: Locale(language),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        builder: (context, child) => handle == null
            ? child!
            : ReaderScope(handle: handle, child: child!),
        home: Scaffold(
          body: Stack(
            children: [
              ReaderSelectionMenu(
                axis: Axis.horizontal,
                selectionRect: const Rect.fromLTWH(200, 220, 150, 26),
                viewportRect: Rect.fromLTWH(0, 0, width, 600),
                annoContent: 'Book A',
                annoCfi: 'range',
                note: store.row,
                notes: store,
                footnote: pdf,
                pdf: pdf,
                decoration: const BoxDecoration(),
                onClose: () => closed++,
                menuConstraints: BoxConstraints(
                  maxWidth: width < 600 ? width - 16 : 580,
                  maxHeight: 440,
                ),
                showTranslationDefault: false,
                horizontalMargin: 8,
                verticalMargin: 8,
                gap: 8,
                initialBottomInset: 0,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, IconData icon) async {
    await tester.tap(find.byIcon(icon).first);
    await tester.pumpAndSettle();
  }

  for (final language in ['ar', 'de']) {
    testWidgets(
      'narrow selection menu has named 48 px targets and reachable overflow in $language',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await show(
          tester,
          width: 320,
          language: language,
          labels: language != 'ar',
        );
        final color = find.ancestor(
          of: find.byIcon(Icons.circle).first,
          matching: find.byType(IconButton),
        );
        expect(tester.getSize(color).shortestSide, greaterThanOrEqualTo(48));
        final l = L10n.of(tester.element(color));
        expect(find.byTooltip(l.colorNames.split(',').first), findsOneWidget);
        final menu = find.byTooltip(l.menuExtra);
        await tester.ensureVisible(menu);
        await tester.pumpAndSettle();
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text(l.contextMenuShare), findsOneWidget);
        expect(store.writes, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'PDF selection offers translation, explanation and no annotation write',
    (tester) async {
      await show(tester, pdf: true);
      expect(find.byIcon(Icons.circle), findsNothing);
      expect(find.byIcon(Icons.translate), findsOneWidget);
      expect(find.byIcon(Icons.info_outline), findsOneWidget);
      expect(store.writes, 0);
    },
  );
  testWidgets('open and cancel a style and thought draft without writing', (
    tester,
  ) async {
    await show(tester);
    expect(find.text('old'), findsOneWidget);
    await tap(tester, EvaIcons.edit_2_outline);
    await tap(tester, Icons.format_underline);
    await tester.enterText(find.byType(TextField), 'new');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(store.writes, 0);
    expect(store.row.readerNote, 'old');
  });
  testWidgets(
    'line type, edit, failed save, retry and close only after commit',
    (tester) async {
      await show(tester);
      await tap(tester, Icons.format_underline);
      expect(store.row.type, 'underline');
      expect(store.row.readerNote, 'old');
      expect(closed, 0);
      await tester.enterText(find.byType(TextField), 'revised');
      await tester.pumpAndSettle();
      store.fail = true;
      await tap(tester, EvaIcons.checkmark_circle_2_outline);
      expect(find.textContaining('批注未保存'), findsOneWidget);
      expect(find.text('revised'), findsOneWidget);
      expect(store.writes, 1);
      expect(closed, 0);
      store.fail = false;
      await tap(tester, EvaIcons.checkmark_circle_2_outline);
      expect(closed, 1);
      expect(store.row.readerNote, 'revised');
      expect(store.row.type, 'underline');
    },
  );
  testWidgets(
    'applying a custom color preserves the note and cancel has no side effect',
    (tester) async {
      await show(tester);
      final l = L10n.of(tester.element(find.byIcon(Icons.palette_outlined)));
      await tap(tester, Icons.palette_outlined);
      await tester.tap(find.text(l.commonCancel));
      await tester.pumpAndSettle();
      expect(store.writes, 0);
      expect(closed, 0);
      await tap(tester, Icons.palette_outlined);
      final input = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(input);
      await tester.enterText(input, '2C55E1');
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.annotationColorAddPreset));
      await tester.pumpAndSettle();
      expect(store.row.readerNote, 'old');
      expect(store.row.color, '2C55E1');
      expect(Prefs().annotationColors, contains('2C55E1'));
      expect(store.writes, 1);
      expect(closed, 1);
    },
  );

  testWidgets(
    'a nested reader invalidates the pending palette even after returning',
    (tester) async {
      final routes = ReaderRoutes();
      await show(tester, handle: routes.push(2));
      final l = L10n.of(tester.element(find.byIcon(Icons.palette_outlined)));
      await tap(tester, Icons.palette_outlined);
      final next = routes.push(3);
      routes.pop(next);
      await tester.tap(find.text(l.commonApply));
      await tester.pumpAndSettle();
      expect(store.writes, 0);
      expect(closed, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('recolor applies only color and waits for success', (
    tester,
  ) async {
    await show(tester);
    store.fail = true;
    await tester.tap(find.byIcon(Icons.circle).at(1));
    await tester.pumpAndSettle();
    expect(closed, 0);
    expect(store.writes, 0);
    store.fail = false;
    await tester.tap(find.byIcon(Icons.circle).at(1));
    await tester.pumpAndSettle();
    expect(closed, 1);
    expect(store.row.readerNote, 'old');
    expect(store.row.color, 'FF0000');
  });
}
