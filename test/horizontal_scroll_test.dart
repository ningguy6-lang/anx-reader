import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/writing_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/widgets/reading_page/style_widget.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'horizontal scrolling is opt-in and independent of writing mode',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = Prefs();
      await prefs.initPrefs();
      expect(prefs.pageTurnStyle, PageTurn.slide);
      prefs.writingMode = WritingModeEnum.horizontalTb;
      prefs.pageTurnStyle = PageTurn.horizontalScroll;
      await prefs.initPrefs();

      expect(prefs.pageTurnStyle.name, 'horizontalScroll');
      expect(prefs.pageTurnStyle.isScrolling, isTrue);
      expect(prefs.pageTurnStyle.isRightToLeft, isTrue);
      expect(prefs.writingMode, WritingModeEnum.horizontalTb);
      prefs.pageTurnStyle = PageTurn.scroll;
      expect(prefs.pageTurnStyle.isScrolling, isTrue);
      expect(prefs.pageTurnStyle.isRightToLeft, isFalse);
      expect(prefs.writingMode, WritingModeEnum.horizontalTb);
    },
  );

  testWidgets('the two scrolling modes have separate Chinese labels', (
    tester,
  ) async {
    await tester.pumpWidget(
      Localizations(
        locale: const Locale('zh', 'CN'),
        delegates: L10n.localizationsDelegates,
        child: Builder(
          builder: (context) => Column(
            children: [
              for (final mode in PageTurn.values) Text(mode.getLabel(context)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('滚动翻页'), findsOneWidget);
    expect(find.text('横向滚动'), findsOneWidget);
  });
}
