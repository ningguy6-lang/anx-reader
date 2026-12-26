import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/read_theme.dart';
import 'package:anx_reader/page/book_player/epub_player.dart';
import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:anx_reader/widgets/common/reader_slider.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/more_settings.dart';
import 'package:anx_reader/widgets/reading_page/reader_controls.dart';
import 'package:anx_reader/widgets/reading_page/style_widget.dart';
import 'package:anx_reader/widgets/reading_page/tts_widget.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final lang in ['zh', 'en', 'ar']) {
      await L10n.delegate.load(Locale(lang));
    }
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({'showActionLabels': true});
    await Prefs().initPrefs();
  });

  for (final (size, lang, scale) in [
    (const Size(320, 560), 'en', 1.65),
    (const Size(740, 310), 'zh', 1.3),
    (const Size(390, 844), 'ar', 1.3),
  ]) {
    testWidgets(
      'style and narration controls keep the toolbar reachable on $size in $lang',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);
        final key = GlobalKey<EpubPlayerState>();
        var actions = 0;
        Widget host(Widget content) => ProviderScope(
          child: MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: Locale(lang),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: ReaderComponentTheme(child: child!),
            ),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.only(top: 72),
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Builder(
                    builder: (context) {
                      final l = L10n.of(context);
                      return ReaderControlPanel(
                        toolbar: ReaderActions([
                          (
                            ui.AnxGlyph.contents,
                            l.readingContents,
                            () => actions++,
                          ),
                          (ui.AnxGlyph.edit, l.navBarNotes, () {}),
                          (ui.AnxGlyph.usage, l.bookshelfProgress, () {}),
                          (ui.AnxGlyph.palette, l.readingPageStyle, () {}),
                          (ui.AnxGlyph.headphones, l.contextMenuNarrate, () {}),
                        ]),
                        content: content,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpWidget(
          host(
            StyleWidget(
              themes: [ReadTheme.builtin(1)],
              epubPlayerKey: key,
              setCurrentPage: (_) {},
              hideAppBarAndBottomBar: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ReaderSlider), findsNWidgets(3));
        final menu = find.byType(PageTurnStyleMenu);
        await tester.ensureVisible(menu);
        await tester.pumpAndSettle();
        final before = tester.getRect(find.byType(ReaderActions));
        final l = L10n.of(tester.element(menu));
        await tester.tap(find.byTooltip(l.readingContents));
        expect(actions, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(host(TtsWidget(epubPlayerKey: key)));
        await tester.pumpAndSettle();
        expect(find.byType(ReaderSlider), findsAtLeastNWidgets(3));
        expect(tester.getRect(find.byType(ReaderActions)), before);
        await tester.tap(find.byTooltip(l.readingContents));
        expect(actions, 2);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'the new reading settings tabs support large text and narrow windows',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 600);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.5)),
              child: ReaderComponentTheme(ink: true, child: child!),
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: TextButton(
                    onPressed: () =>
                        showMoreSettings(context, ReadingSettings.style),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final tabs = find.byType(ui.AnxTabs);
      final l = L10n.of(tester.element(tabs));
      for (final item in [
        l.readingPageOther,
        l.readingPageReading,
        l.readingPageStyle,
      ]) {
        await tester.tap(find.descendant(of: tabs, matching: find.text(item)));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (item == l.readingPageReading) {
          for (final section in [
            l.readingPageHeaderSettings,
            l.readingPageFooterSettings,
          ]) {
            final title = find.text(section);
            await tester.ensureVisible(title);
            await tester.pumpAndSettle();
            await tester.tap(title);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
        }
      }
    },
  );
}
