import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/book_note.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart' show navigatorKey;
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
  Future<void> show(WidgetTester tester) async {
    closed = 0;
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    store = _Notes();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        locale: const Locale('zh'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Stack(
            children: [
              ReaderSelectionMenu(
                axis: Axis.horizontal,
                selectionRect: const Rect.fromLTWH(200, 220, 150, 26),
                viewportRect: const Rect.fromLTWH(0, 0, 800, 600),
                annoContent: 'Book A',
                annoCfi: 'range',
                note: store.row,
                notes: store,
                footnote: false,
                decoration: const BoxDecoration(),
                onClose: () => closed++,
                menuConstraints: const BoxConstraints(
                  maxWidth: 580,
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
