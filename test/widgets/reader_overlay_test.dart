import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/widgets/bookshelf/sync_button.dart';
import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:anx_reader/widgets/common/reader_dialog.dart';
import 'package:anx_reader/widgets/common/reader_drawer.dart';
import 'package:anx_reader/widgets/common/reader_sheet.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../vault_session_test.dart' show TestStore;

class _LocalSession extends VaultSession {
  _LocalSession() : super(TestStore());

  @override
  bool get unlocked => true;

  @override
  Future<void> initialize() async {}
}

void main() {
  testWidgets('a reader sheet and a dialog retain their own book route', (
    tester,
  ) async {
    final routes = ReaderRoutes();
    final reader = routes.push(71);
    ReaderHandle? fromSheet;
    ReaderHandle? fromDialog;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        builder: (context, child) => ReaderComponentTheme(child: child!),
        home: ReaderScope(
          handle: reader,
          child: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showReaderSheet<void>(
                  context: context,
                  builder: (context) {
                    fromSheet = ReaderScope.of(context);
                    return TextButton(
                      onPressed: () => showReaderDialog<void>(
                        context: context,
                        builder: (context) {
                          fromDialog = ReaderScope.of(context);
                          return const ReaderDialog(content: Text('passage'));
                        },
                      ),
                      child: const Text('Options'),
                    );
                  },
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(fromSheet, same(reader));
    await tester.tap(find.text('Options'));
    await tester.pumpAndSettle();
    expect(fromDialog, same(reader));
    final active = fromDialog!.capture();
    final next = routes.push(72);
    expect(active(), isFalse);
    routes.pop(next);
    expect(active(), isFalse);
    expect(tester.takeException(), isNull);
  });

  for (final size in [
    const Size(320, 640),
    const Size(390, 844),
    const Size(844, 390),
  ]) {
    testWidgets(
      'Vault sync controls stay reachable with long messages on $size',
      (tester) async {
        final session = _LocalSession()
          ..message = 'Synthetic local detail. ' * 90;
        addTearDown(session.dispose);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(bottom: 34),
                textScaler: const TextScaler.linear(1.6),
              ),
              child: ReaderComponentTheme(child: child!),
            ),
            home: Scaffold(body: SyncButton(session: session)),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('加密同步'));
        await tester.pumpAndSettle();
        final sync = find.text('立即同步');
        final settings = find.text('同步设置');
        for (final action in [sync, settings]) {
          expect(action.hitTestable(), findsOneWidget);
          expect(
            tester.getRect(action).bottom,
            lessThanOrEqualTo(size.height - 34),
          );
        }
        await tester.drag(
          find.byType(CustomScrollView).first,
          const Offset(0, -1000),
        );
        await tester.pumpAndSettle();
        expect(sync.hitTestable(), findsOneWidget);
        expect(settings.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(ui.AnxSnapSheet), findsNothing);
      },
    );
  }

  for (final display in ui.Display.values) {
    for (final dark in [false, true]) {
      testWidgets('drawer and sheet share $display material (dark=$dark)', (
        tester,
      ) async {
        final scaffold = GlobalKey<ScaffoldState>();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: dark ? Brightness.dark : Brightness.light,
            ),
            builder: (context, child) => ui.AnxTheme(
              display: display,
              motion: true,
              dark: dark,
              child: child!,
            ),
            home: Scaffold(
              key: scaffold,
              drawer: const ReaderDrawer(child: Text('Contents')),
              body: const ColoredBox(
                color: Colors.blue,
                child: SizedBox.expand(),
              ),
            ),
          ),
        );
        scaffold.currentState!.openDrawer();
        await tester.pumpAndSettle();
        final surface = find.byType(ui.AnxOverlaySurface);
        expect(surface, findsOneWidget);
        final filter = tester.widget<BackdropFilter>(
          find.descendant(of: surface, matching: find.byType(BackdropFilter)),
        );
        expect(filter.enabled, display == ui.Display.liquid);
        final drawer = tester.widget<Drawer>(find.byType(Drawer));
        expect(drawer.backgroundColor, Colors.transparent);
        final decoration =
            tester
                    .widget<Container>(
                      find
                          .descendant(
                            of: surface,
                            matching: find.byType(Container),
                          )
                          .first,
                    )
                    .decoration!
                as BoxDecoration;
        if (display == ui.Display.liquid) {
          expect(decoration.color, isNull);
          expect(decoration.gradient, isNotNull);
        } else {
          expect(decoration.color!.a, 1);
          expect(decoration.gradient, isNull);
        }
        expect(
          ui.AnxTheme.of(tester.element(surface)).motion,
          display != ui.Display.ink,
        );
        expect(find.text('Contents').hitTestable(), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Contents'), findsNothing);
      });
    }
  }
}
