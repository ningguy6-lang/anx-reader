import 'dart:async';

import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/tts/tts_sleep_timer.dart';
import 'package:anx_reader/widgets/reading_page/tts_sleep_timer_control.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('one deadline survives closing the panel, changes and cancels', (
    tester,
  ) async {
    var stops = 0;
    final timer = TtsSleepTimer(
      () async => stops++,
      now: tester.binding.clock.now,
    );
    addTearDown(timer.dispose);
    const locale = Locale('zh', 'CN');
    final l = (await tester.runAsync(() => L10n.delegate.load(locale)))!;
    Widget app(bool open) => MaterialApp(
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 320,
          child: open ? TtsSleepTimerControl(timer: timer) : null,
        ),
      ),
    );
    await tester.pumpWidget(app(true));
    await tester.pumpAndSettle();
    expect(find.text(l.ttsStopAfter(0)), findsOneWidget);
    await tester.tap(find.text(l.ttsSleepTimer));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.commonMinutesFull(15)));
    await tester.pump();
    expect(find.text(l.ttsStopAfter(15)), findsOneWidget);
    await tester.tap(find.text(l.commonConfirm));
    await tester.pumpAndSettle();
    expect(find.text('15:00'), findsOneWidget);

    await tester.pumpWidget(app(false));
    await tester.pump(const Duration(minutes: 4, seconds: 23));
    await tester.pumpWidget(app(true));
    expect(find.text('10:37'), findsOneWidget);
    await tester.tap(find.text(l.ttsSleepTimer));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.commonMinutesFull(90)));
    await tester.pump();
    await tester.tap(find.text(l.commonConfirm));
    await tester.pumpAndSettle();
    expect(find.text('01:30:00'), findsOneWidget);
    await tester.pump(const Duration(minutes: 11));
    expect(stops, 0);
    await tester.tap(find.byTooltip(l.ttsCancelTimer));
    await tester.pumpAndSettle();
    expect(timer.remaining, isNull);
    await tester.pump(const Duration(hours: 2));
    expect(stops, 0);
  });

  testWidgets(
    'screen-off expiry is independent of frames and fires only once',
    (tester) async {
      var stops = 0;
      final timer = TtsSleepTimer(
        () async => stops++,
        now: tester.binding.clock.now,
      );
      addTearDown(timer.dispose);
      timer.start(const Duration(minutes: 1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      try {
        await tester.pump(const Duration(seconds: 59));
        expect(stops, 0);
        await tester.pump(const Duration(seconds: 1));
        expect(stops, 1);
        expect(timer.remaining, isNull);
      } finally {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      expect(timer.expireIfDue(), isFalse);
      await tester.pump(const Duration(hours: 1));
      expect(stops, 1);
    },
  );

  testWidgets('overdue playback cannot resume before a delayed alarm runs', (
    tester,
  ) async {
    var now = DateTime(2026);
    final stopping = Completer<void>();
    var stops = 0;
    final timer = TtsSleepTimer(() async {
      stops++;
      await stopping.future;
    }, now: () => now);
    addTearDown(timer.dispose);
    timer.start(const Duration(minutes: 10));
    now = now.add(const Duration(minutes: 12));
    expect(timer.remaining, Duration.zero);
    expect(timer.expireIfDue(), isTrue);
    expect(timer.expireIfDue(), isFalse);
    stopping.complete();
    await tester.pump(const Duration(minutes: 11));
    expect(stops, 1);
  });
}
