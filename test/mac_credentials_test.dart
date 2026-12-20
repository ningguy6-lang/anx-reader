import 'dart:async';
import 'dart:io';

import 'package:anx_reader/page/mac_credentials.dart';
import 'package:anx_reader/page/settings_page/conversion.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'library stays interactive through pending and denied access without retries',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      final pending = Completer<void>();
      for (final name in [
        'credentials',
        'ai-device',
        'conversion-device',
        'vault-device',
      ]) {
        final channel = MethodChannel('anx/$name');
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add('$name/${call.method}');
          await pending.future;
          throw PlatformException(code: 'keychain');
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }

      int taps = 0;
      Widget app(Widget page) => ProviderScope(
        child: MaterialApp(
          home: MacCredentials(child: Scaffold(body: page)),
        ),
      );
      final library = app(
        TextButton(onPressed: () => taps++, child: const Text('书架')),
      );
      await tester.pumpWidget(library);
      await tester.tap(find.text('书架'));
      expect(taps, 1);
      final concurrent = SystemDeviceStore.openSession();
      expect(calls, ['credentials/open']);
      pending.complete();
      await tester.pump();
      expect(await concurrent, isFalse);
      await tester.tap(find.text('书架'));
      expect(taps, 2);
      expect(await SystemDeviceStore.openSession(), isFalse);
      await expectLater(const SystemDeviceStore.ai().read(), throwsStateError);
      await expectLater(const SystemDeviceStore().delete(), throwsStateError);
      await expectLater(
        const SystemDeviceStore.ai().write('ignored'),
        throwsStateError,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(app(const ConversionSettings()));
      await tester.pumpAndSettle();
      expect(find.text(SystemDeviceStore.lockedMessage), findsOneWidget);
      expect(calls, ['credentials/open']);
    },
    skip: !Platform.isMacOS,
  );
}
