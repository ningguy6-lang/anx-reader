import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/widgets/common/anx_segmented_button.dart';
import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:anx_reader/widgets/common/reader_sheet.dart';
import 'package:anx_reader/widgets/common/reader_slider.dart';
import 'package:anx_reader/widgets/settings/settings_tile.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/widgets/common/reader_swipe_row.dart';
import 'package:flutter/services.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget host(Widget body, {bool ink = false}) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  builder: (_, child) =>
      ReaderComponentTheme(ink: ink, radius: 8, child: child!),
  home: Scaffold(body: body),
);

void main() {
  testWidgets('host controls forward existing callbacks in ink mode', (
    tester,
  ) async {
    var switched = false;
    Set<int>? selection;
    double? value;
    await tester.pumpWidget(
      host(
        Column(
          children: [
            SettingsTile.switchTile(
              initialValue: false,
              onToggle: (v) => switched = v,
              title: const Text('Sync'),
            ),
            AnxSegmentedButton<int>(
              segments: const [
                SegmentButtonItem(value: 0, label: 'A'),
                SegmentButtonItem(value: 1, label: 'B'),
              ],
              selected: const {0},
              onSelectionChanged: (v) => selection = v,
            ),
            ReaderSlider(
              label: 'Cover width',
              value: 85,
              min: 80,
              max: 260,
              divisions: 18,
              onChanged: (v) => value = v,
            ),
          ],
        ),
        ink: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ui.AnxSwitch));
    expect(switched, isTrue);
    await tester.tap(find.text('B'));
    expect(selection, {1});
    final rect = tester.getRect(find.byType(ui.AnxSlider));
    await tester.tapAt(rect.centerRight - const Offset(2, 0));
    expect(value, 260);
    final context = tester.element(find.byType(ui.AnxSlider));
    expect(ui.AnxTheme.of(context).motion, isFalse);
    expect(ui.AnxTheme.of(context).corners(32), BorderRadius.circular(8));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'production sheet expands and returns the original route result',
    (tester) async {
      String? result;
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) {
              return TextButton(
                child: const Text('Open'),
                onPressed: () async {
                  result = await showReaderSheet<String>(
                    context: context,
                    builder: (context) => TextButton(
                      onPressed: () => Navigator.of(context).pop('selected'),
                      child: const Text('Select'),
                    ),
                  );
                },
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const ValueKey('sheetBody'));
      final initial = tester.getSize(sheet).height;
      await tester.tap(find.byKey(const ValueKey('sheetGrip')));
      await tester.pumpAndSettle();
      expect(tester.getSize(sheet).height, greaterThan(initial * 1.6));
      await tester.tap(find.text('Select'));
      await tester.pumpAndSettle();
      expect(result, 'selected');
      expect(sheet, findsNothing);
    },
  );

  testWidgets(
    'both navigation layouts keep all visible destinations reachable',
    (tester) async {
      const targets = <ui.AnxDestination>[
        ('shelf', 'Shelf', ui.AnxGlyph.shelf),
        ('stats', 'Statistics', ui.AnxGlyph.bars),
        ('ai', 'AI', ui.AnxGlyph.spark),
        ('notes', 'Notes', ui.AnxGlyph.note),
        ('settings', 'Settings', ui.AnxGlyph.settings),
      ];
      for (final wide in [false, true]) {
        var current = 0;
        await tester.pumpWidget(
          host(
            Center(
              child: SizedBox(
                width: wide ? 95 : 300,
                child: StatefulBuilder(
                  builder: (_, update) => ui.AnxNavigation(
                    items: targets,
                    current: current,
                    wide: wide,
                    onSelect: (i) => update(() => current = i),
                  ),
                ),
              ),
            ),
            ink: wide,
          ),
        );
        await tester.pumpAndSettle();
        for (final (i, target) in targets.indexed) {
          final item = find.byKey(ValueKey('tab-${target.$1}'));
          await tester.tap(item);
          await tester.pumpAndSettle();
          expect(current, i);
          expect(tester.widget<ui.AnxPress>(item).selected, isTrue);
        }
      }
    },
  );

  testWidgets(
    'swiping in either direction preserves note width and long press',
    (tester) async {
      var selections = 0, actions = 0;
      await tester.pumpWidget(
        host(
          ReaderSwipeRow(
            actions: [
              ui.AnxMenuItem('Share', ui.AnxGlyph.share, () => actions++),
              ui.AnxMenuItem('Edit', ui.AnxGlyph.edit, () {}),
            ],
            child: ListTile(
              title: const Text('Note'),
              onLongPress: () => selections++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final row = find.byType(ListTile);
      final initial = tester.getSize(row);
      for (final dx in [-160.0, 160.0]) {
        await tester.drag(row, Offset(dx, 0));
        await tester.pumpAndSettle();
        expect(tester.getSize(row), initial);
        expect(selections, 0);
        await tester.tap(
          find.byWidgetPredicate((w) => w is ui.AnxPress && w.label == 'Share'),
        );
        await tester.pumpAndSettle();
      }
      expect(actions, 2);
      await tester.longPress(row);
      await tester.pumpAndSettle();
      expect(selections, 1);
      expect(actions, 2);
    },
  );

  testWidgets('a half star can be selected and cleared', (tester) async {
    var score = 0.0;
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 168,
          child: StatefulBuilder(
            builder: (_, update) => ui.AnxRating(
              label: 'Rating',
              value: score,
              onChanged: (v) => update(() => score = v),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final star = find.byWidgetPredicate(
      (w) => w is ui.AnxPress && w.label == 'Rating 3.5/5',
    );
    for (final expected in [3.5, 0.0]) {
      await tester.tap(star);
      await tester.pumpAndSettle();
      expect(score, expected);
    }
  });

  testWidgets('app toasts show the supplied icon and expire in ink mode', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        builder: (context, child) => ReaderComponentTheme(
          ink: true,
          child: AnxToast.wrap(context, child!),
        ),
        home: const Scaffold(),
      ),
    );
    await tester.pumpAndSettle();
    AnxToast.show('Saved', icon: const Icon(Icons.check), duration: 900);
    await tester.pump();
    expect(find.text('Saved'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsNothing);
  });

  testWidgets('the packaged interface font includes its license', (
    tester,
  ) async {
    final license = await rootBundle.loadString(
      'packages/anx_reader_ui/assets/licenses/Sans-OFL.txt',
    );
    expect(license, contains('SIL Open Font License'));
  });
}
