import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/page/settings_page/more_settings_page.dart';
import 'package:anx_reader/page/settings_page/settings_page.dart';
import 'package:anx_reader/widgets/ai/selection_prompt_dialog.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/theme.dart';
import 'package:anx_reader/dao/database.dart' show createThemeSQL;
import 'package:anx_reader/main.dart' show navigatorKey;
import 'package:anx_reader/models/read_theme.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/widgets/reading_page/style_widget.dart';
import 'package:anx_reader/widgets/reading_page/theme_editor.dart';
import 'package:anx_reader/models/book_style.dart';
import 'package:anx_reader/page/settings_page/appearance.dart';
import 'package:anx_reader/page/book_player/epub_player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class TestDao extends ThemeDao {
  TestDao(this.db);
  final Database db;
  @override
  Future<Database> get database async => db;
}

ReadTheme entry(int id) => ReadTheme(
  id: id,
  backgroundColor: 'ff303030',
  textColor: 'ffbbbbbb',
  backgroundImagePath: '',
);
Widget shell(Widget child) => MaterialApp(
  navigatorKey: navigatorKey,
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  locale: const Locale('zh'),
  theme: ThemeData(
    platform: TargetPlatform.android,
    visualDensity: VisualDensity.standard,
  ),
  home: Scaffold(body: child),
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await L10n.delegate.load(const Locale('zh'));
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'themeMode': 'dark',
      'openBookAnimation': true,
    });
    await Prefs().initPrefs();
  });
  test(
    'overlapping preference initializations share one notification',
    () async {
      var count = 0;
      void notified() => count++;
      Prefs().addListener(notified);
      addTearDown(() => Prefs().removeListener(notified));
      final first = Prefs().initPrefs();
      expect(Prefs().initPrefs(), same(first));
      await first;
      expect(count, 1);
    },
  );
  for (final prompt in [AiPrompts.summaryTheChapter, AiPrompts.translate]) {
    testWidgets('$prompt reset can be cancelled, save persists across reopen', (
      t,
    ) async {
      expect(await Prefs().saveAiPrompt(prompt, 'custom'), isTrue);
      await t.pumpWidget(
        shell(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => editSelectionPrompt(
                context,
                identifier: prompt,
                variables: prompt == AiPrompts.translate ? null : ['book'],
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final l = L10n.of(t.element(find.text('open')));
      for (final save in [false, true]) {
        await t.tap(find.text('open'));
        await t.pumpAndSettle();
        expect(
          t.widget<TextField>(find.byType(TextField)).controller!.text,
          'custom',
        );
        await t.tap(find.text(l.commonReset));
        await t.pumpAndSettle();
        expect(Prefs().getAiPrompt(prompt), 'custom');
        await t.tap(find.text(save ? l.commonSave : l.commonCancel));
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        await Prefs().initPrefs();
        expect(
          Prefs().getAiPrompt(prompt),
          save ? prompt.getPrompt() : 'custom',
        );
      }
    });
  }
  Finder category(ui.AnxGlyph glyph) => find.byWidgetPredicate(
    (widget) => widget is ui.AnxLineIcon && widget.glyph == glyph,
  );

  testWidgets('settings navigation switches between one and two columns', (
    t,
  ) async {
    addTearDown(() => t.binding.setSurfaceSize(null));
    for (final width in [320.0, 390.0, 599.0, 600.0, 601.0, 1100.0, 390.0]) {
      await t.binding.setSurfaceSize(Size(width, 840));
      await t.pumpWidget(
        shell(const ProviderScope(child: SubMoreSettings(root: true))),
      );
      await t.pumpAndSettle();
      expect(
        find.byType(SettingsPageBody),
        width > 600 ? findsOneWidget : findsNothing,
      );
      expect(category(ui.AnxGlyph.sync), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    await t.tap(category(ui.AnxGlyph.palette));
    await t.pumpAndSettle();
    expect(find.byType(AppearanceSetting), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(SettingsPageBody), findsNothing);
  });
  test('theme IDs and guards survive gaps, duplicates and minimum', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute(createThemeSQL);
    final dao = TestDao(db);
    expect((await dao.selectThemes()).map((t) => t.id), [1, 2]);
    await dao.insertTheme(entry(3));
    await dao.insertTheme(entry(4));
    await expectLater(dao.deleteTheme(1), throwsStateError);
    await dao.deleteTheme(3);
    await expectLater(dao.deleteTheme(3), throwsStateError);
    await expectLater(dao.updateTheme(entry(3)), throwsStateError);
    expect((await dao.selectThemes()).map((t) => t.id), [1, 2, 4]);
  });
  test('read style rejects invalid persisted size and line height', () {
    final style = BookStyle.fromJson(
      BookStyle().toJson().replaceAll('1.8', '0').replaceAll('1.4', '0.5'),
    );
    expect(style.lineHeight, BookStyle.minLine);
    expect(style.fontSize, BookStyle.minFont);
  });
  testWidgets('cancel color does not change draft or original', (t) async {
    final initial = entry(3);
    await t.pumpWidget(shell(ThemeEditor(initial)));
    await t.pumpAndSettle();
    await t.tap(find.byType(ListTile).first);
    await t.pumpAndSettle();
    t
        .widget<ColorPicker>(find.byType(ColorPicker))
        .onColorChanged(const Color(0xff112233));
    await t.tap(find.text('取消').last);
    await t.pumpAndSettle();
    expect(initial.backgroundColor, 'ff303030');
    expect(
      t.widget<CircleAvatar>(find.byType(CircleAvatar).first).backgroundColor,
      const Color(0xff303030),
    );
  });
  testWidgets('actual theme index gap', (t) async {
    Prefs().saveReadThemeToPrefs(entry(3));
    await t.pumpWidget(
      shell(
        SingleChildScrollView(
          child: StyleWidget(
            themes: [entry(1), entry(3), entry(5)],
            epubPlayerKey: GlobalKey<EpubPlayerState>(),
            setCurrentPage: (_) {},
            hideAppBarAndBottomBar: () {},
            showTitle: false,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final widths = t
        .widgetList<Container>(find.byType(Container))
        .map((w) => w.decoration)
        .whereType<BoxDecoration>()
        .where(
          (d) => d.borderRadius != null && d.color == const Color(0xff303030),
        )
        .map((d) => (d.border as Border).top.width)
        .toList();
    expect(widths, [1, 3, 1]);
  });
  testWidgets('e ink on and off', (t) async {
    await t.pumpWidget(shell(const AppearanceSetting()));
    await t.pumpAndSettle();
    for (int i = 0; i < 2; i++) {
      await t.ensureVisible(find.byIcon(Icons.contrast));
      await t.tap(find.byIcon(Icons.contrast));
      await t.pumpAndSettle();
    }
    expect(Prefs().themeMode, ThemeMode.dark);
    expect(Prefs().openBookAnimation, true);
  });
  testWidgets('horizontal aspect ratio actual framework same delegate', (
    t,
  ) async {
    for (final many in [1, 2]) {
      await t.pumpWidget(
        shell(
          SizedBox(
            height: (80 * 2.1 + 55) * many + 32,
            child: GridView.builder(
              scrollDirection: Axis.horizontal,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: many,
                mainAxisSpacing: 16,
                crossAxisSpacing: 16,
                childAspectRatio: 2.1 / 1,
              ),
              itemBuilder: (_, i) =>
                  ColoredBox(key: ValueKey(i), color: Colors.red),
              itemCount: 8,
              padding: const EdgeInsets.only(bottom: 8),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final sz = t.getSize(find.byKey(const ValueKey(0)));
      expect(sz.height / sz.width, closeTo(2.1, 0.0001));
    }
  });
}
