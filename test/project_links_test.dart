import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart' show navigatorKey;
import 'package:anx_reader/providers/fonts.dart';
import 'package:anx_reader/utils/check_update.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/widgets/settings/about.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'default build skips both update checks and all online font requests',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await Prefs().initPrefs();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigatorKey, home: const Scaffold()),
      );
      expect(navigatorKey.currentContext, isNotNull);
      final container = ProviderContainer.test();
      var clients = 0;
      await HttpOverrides.runZoned(
        () async {
          expect(EnvVar.enableCheckUpdate, isFalse);
          expect(EnvVar.enableOnlineFonts, isFalse);
          await checkUpdate(false);
          await checkUpdate(true);
          expect(Prefs().prefs.containsKey('lastShowUpdate'), isFalse);
          expect(await container.read(fontsProvider.future), isEmpty);
          await container
              .read(fontDownloadsProvider.notifier)
              .startDownload(
                const RemoteFontModel(
                  id: 'example',
                  name: 'Example',
                  files: ['test.ttf'],
                  size: 10,
                  preview: 'preview.png',
                  desc: '',
                  official: '',
                  license: LicenseModel(name: '', url: ''),
                ),
              );
          expect(container.read(fontDownloadsProvider), isEmpty);
        },
        createHttpClient: (_) {
          clients++;
          throw StateError('Unexpected HTTP client');
        },
      );
      expect(clients, 0);
    },
  );

  testWidgets('About opens only the fork pages, each on an explicit tap', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final opened = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.method, 'launch');
      opened.add(call.arguments['url'] as String);
      return true;
    });
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const Scaffold(),
      ),
    );
    await tester.pumpAndSettle();
    expect(navigatorKey.currentContext, isNotNull);
    await tester.runAsync(openAboutDialog);
    await tester.pumpAndSettle();

    final l10n = L10n.of(tester.element(find.byType(AlertDialog)));
    expect(find.text(l10n.appVersion), findsOneWidget);
    expect(find.text(l10n.appLicense), findsOneWidget);
    expect(find.text(l10n.aboutCheckForUpdates), findsNothing);
    expect(find.byType(ListTile), findsNWidgets(6));
    expect(opened, isEmpty);
    const repo = 'https://github.com/ningguy6-lang/anx-reader';
    final links = {
      'GitHub': repo,
      'GitHub Issues': '$repo/issues',
      'GitHub Releases': '$repo/releases',
      l10n.appAuthor: '$repo/graphs/contributors',
    };
    for (final label in links.keys) {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pump();
    }
    expect(opened, orderedEquals(links.values));
  });
}
