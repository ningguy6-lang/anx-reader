import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/page/search/settings_index.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../ai_delivery_test.dart' show alice;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final prefs = Prefs();
  final a = Book.mock().copyWith(id: 1, title: 'A private book', author: 'A');
  final b = Book.mock().copyWith(id: 2, title: 'Second book', author: 'B');
  var loads = 0;

  setUpAll(() async {
    for (final language in ['en', 'zh', 'ar']) {
      await L10n.delegate.load(Locale(language));
    }
  });
  setUp(() async {
    loads = 0;
    SharedPreferences.setMockInitialValues({});
    await prefs.initPrefs();
  });

  Future<void> open(
    WidgetTester t, {
    Size size = const Size(1020, 812),
    double scale = 1,
    String lang = 'zh',
    bool ink = false,
    bool dark = false,
    Widget? body,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        locale: Locale(lang),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: ReaderComponentTheme(ink: ink, child: child!),
        ),
        home: Scaffold(
          body:
              body ??
              AiPrivacySettings(
                loadBooks: () async {
                  loads++;
                  return [a, b];
                },
              ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Finder byId(String id) => find.byKey(ValueKey('privacy-$id'));
  Future<void> tap(WidgetTester t, String id) async {
    final item = byId(id);
    expect(item, findsOneWidget, reason: id);
    await t.ensureVisible(item);
    await t.pumpAndSettle();
    expect(item.hitTestable(), findsOneWidget, reason: id);
    await t.tap(item);
    await t.pumpAndSettle();
  }

  for (final size in [
    const Size(1020, 812),
    const Size(640, 540),
    const Size(360, 700),
  ]) {
    testWidgets(
      'all four choices and PDF disclosure fit on $size without opening any lists',
      (t) async {
        await prefs.saveAllAiSwitches(true);
        final original = prefs.aiPrivacy;
        await open(t, size: size);
        expect(find.byType(ui.AnxSwitch), findsNWidgets(4));
        for (final item in AiData.values) {
          expect(byId(item.name).hitTestable(), findsOneWidget);
        }
        expect(byId('help').hitTestable(), findsOneWidget);
        expect(find.textContaining('整份 PDF 上传'), findsOneWidget);
        expect(find.textContaining('扩展权限'), findsNothing);
        expect(find.byType(CheckboxListTile), findsNothing);
        expect(find.textContaining('白名单'), findsNothing);
        final scroll = t.state<ScrollableState>(find.byType(Scrollable).first);
        expect(scroll.position.maxScrollExtent, 0);
        await tap(t, 'expand-bookText');
        expect(find.byType(CheckboxListTile), findsNWidgets(4));
        expect(byId('rules-bookText'), findsOneWidget);
        await tap(t, 'expand-notes');
        expect(byId('rules-bookText'), findsNothing);
        expect(byId('use-pdf'), findsNothing);
        expect(find.byType(CheckboxListTile), findsNWidgets(2));
        await tap(t, 'expand-notes');
        expect(find.byType(CheckboxListTile), findsNothing);
        expect(prefs.aiPrivacy, same(original));
        expect(loads, 0);
      },
    );
  }

  testWidgets(
    'shortcuts require confirmation, manual edits update the summary, off revokes immediately',
    (t) async {
      await open(t);
      final original = prefs.aiPrivacy;
      await tap(t, 'selection-only');
      expect(prefs.aiPrivacy, same(original));
      expect(find.textContaining('整份 PDF'), findsOneWidget);
      await tap(t, 'cancel-selection');
      expect(prefs.aiPrivacy, same(original));
      await tap(t, 'selection-only');
      await tap(t, 'confirm-selection');
      expect(prefs.aiPrivacy.preset, AiPrivacyPreset.selection);
      expect(prefs.aiPrivacy.allowed, {AiData.bookText});
      await tap(t, 'expand-bookText');
      await tap(t, 'use-pdf');
      expect(prefs.aiPrivacy.preset, isNull);
      expect(find.text('已自定义权限'), findsOneWidget);
      await tap(t, 'bookText');
      expect(prefs.aiPrivacy.allowed, isEmpty);
      expect(prefs.aiPrivacy.rule(AiData.bookText).uses, {AiExtra.pdf});
      await tap(t, 'bookText');
      expect(
        prefs.aiPrivacy.permits(AiData.bookText, a.privacyKey, AiExtra.pdf),
        isTrue,
      );
      await tap(t, 'promptTemplate');
      expect(prefs.aiPrivacy.canGeneratePrompt, isTrue);
      await tap(t, 'deny-all');
      expect(prefs.aiPrivacy.preset, AiPrivacyPreset.off);
      expect(prefs.aiPrivacy.canGeneratePrompt, isFalse);
      expect(prefs.aiPrivacy.rule(AiData.bookText).uses, isEmpty);
      expect(loads, 0);
    },
  );

  testWidgets('confirmation cannot overwrite a more recent revocation', (
    t,
  ) async {
    await prefs.saveAllAiSwitches(true);
    await open(t);
    await tap(t, 'selection-only');
    await prefs.saveAllAiSwitches(false);
    await t.pumpAndSettle();
    await tap(t, 'confirm-selection');
    expect(prefs.aiPrivacy.allowed, isEmpty);
    expect(prefs.aiPrivacy.preset, AiPrivacyPreset.off);
  });

  testWidgets(
    'book checkboxes never grant a category and widening an active scope requires confirmation',
    (t) async {
      await open(t, size: const Size(390, 680));
      await tap(t, 'expand-bookText');
      await tap(t, 'rules-bookText');
      expect(loads, 1);
      await tap(t, 'include-2');
      expect(prefs.aiPrivacy.rule(AiData.bookText).blacklist, {b.privacyKey});
      await tap(t, 'only-listed');
      await tap(t, 'include-1');
      expect(prefs.aiPrivacy.rule(AiData.bookText).whitelist, {a.privacyKey});
      expect(prefs.aiPrivacy.allowed, isEmpty);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await tap(t, 'bookText');
      expect(prefs.aiPrivacy.permits(AiData.bookText, b.privacyKey), isFalse);
      await tap(t, 'rules-bookText');
      await tap(t, 'only-listed');
      expect(byId('confirm-broader'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(prefs.aiPrivacy.rule(AiData.bookText).onlyListed, isTrue);
      await tap(t, 'only-listed');
      await tap(t, 'confirm-broader');
      expect(prefs.aiPrivacy.rule(AiData.bookText).onlyListed, isFalse);
      expect(prefs.aiPrivacy.rule(AiData.bookText).whitelist, {a.privacyKey});
      expect(prefs.aiPrivacy.permits(AiData.bookText, a.privacyKey), isTrue);
      expect(prefs.aiPrivacy.permits(AiData.bookText, b.privacyKey), isFalse);
      expect(prefs.aiPrivacy.rule(AiData.notes).filtered, isFalse);
      expect(loads, 2);
    },
  );

  for (final (lang, ink) in [('zh', true), ('en', false), ('ar', false)]) {
    testWidgets(
      'large text at phone width keeps disclosures, help and book rules usable in $lang',
      (t) async {
        await prefs.saveAllAiSwitches(true);
        await open(
          t,
          size: const Size(320, 568),
          lang: lang,
          scale: 1.6,
          ink: ink,
          dark: !ink,
        );
        await tap(t, 'help');
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await tap(t, 'expand-readingInfo');
        await tap(t, 'use-activity');
        expect(
          prefs.aiPrivacy.available(AiData.readingInfo, AiExtra.activity),
          isFalse,
        );
        await tap(t, 'rules-readingInfo');
        await tap(t, 'only-listed');
        await tap(t, 'include-1');
        expect(prefs.aiPrivacy.rule(AiData.readingInfo).whitelist, {
          a.privacyKey,
        });
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await tap(t, 'selection-only');
        await tap(t, 'confirm-selection');
        expect(prefs.aiPrivacy.preset, AiPrivacyPreset.selection);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'large type leaves the two revocation actions independent of sharing choices',
    (t) async {
      await prefs.saveChatTools(alice, ['calculator']);
      await prefs.setReadingAnalysisApprovedScope('model-and-scope');
      await prefs.saveAllAiSwitches(true);
      await open(
        t,
        size: const Size(320, 568),
        lang: 'en',
        scale: 1.75,
        dark: true,
      );
      await tap(t, 'selection-only');
      await tap(t, 'confirm-selection');
      expect(prefs.hasToolApprovals, isTrue);
      expect(prefs.readingAnalysisApprovedScope, 'model-and-scope');
      await tap(t, 'revoke-tools');
      expect(prefs.hasToolApprovals, isFalse);
      expect(prefs.readingAnalysisApprovedScope, 'model-and-scope');
      await tap(t, 'restore-reminder');
      expect(prefs.readingAnalysisApprovedScope, isNull);
      expect(prefs.aiPrivacy.preset, AiPrivacyPreset.selection);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'settings search reveals exactly the requested use or list without changing permissions',
    (t) async {
      await open(
        t,
        size: const Size(340, 550),
        body: Builder(
          builder: (context) {
            final l = L10n.of(context);
            final index = settingsIndex(context);
            return Column(
              children: [
                for (final term in [
                  l.extraLabel(AiExtra.pdf),
                  l.bookListLabel(AiData.readingInfo),
                  '仅选文',
                ])
                  TextButton(
                    onPressed: () =>
                        SettingLink.search(index, term, l).first.open(context),
                    child: Text(term),
                  ),
              ],
            );
          },
        ),
      );
      final original = prefs.aiPrivacy;
      final l = L10n.of(t.element(find.byType(Scaffold)));
      for (final (term, id) in [
        (l.extraLabel(AiExtra.pdf), 'use-pdf'),
        (l.bookListLabel(AiData.readingInfo), 'rules-readingInfo'),
        ('仅选文', 'selection-only'),
      ]) {
        await t.tap(find.text(term));
        await t.pumpAndSettle();
        expect(find.byType(SettingFocus), findsOneWidget);
        expect(byId(id).hitTestable(), findsOneWidget);
        expect(prefs.aiPrivacy, same(original));
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
      }
    },
  );
}
