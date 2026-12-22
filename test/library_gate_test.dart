import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/page/library_gate.dart';
import 'package:anx_reader/page/settings_page/backup_schedule.dart';
import 'package:anx_reader/page/settings_page/sync.dart';
import 'package:anx_reader/service/local_library/protection.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/widgets/settings/local_backup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_library_test.dart' show libraryFixture, password;
import 'vault_session_test.dart' show TestStore;

Future<void> _tap(WidgetTester tester, String text) async {
  final target = find.text(text).last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LibraryProtection library;
  late VaultSession session;
  late TestStore store;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    root = await Directory.systemTemp.createTemp('library-widget-');
    library = await libraryFixture(root);
    store = TestStore();
    session = VaultSession(store, library: library);
    await session.initialize();
  });
  tearDown(() async {
    session.dispose();
    library.close();
    await root.delete(recursive: true);
  });

  for (final width in [320.0, 1024.0]) {
    testWidgets(
      'master security settings at $width, default off and reversible setup',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 640),
                textScaler: TextScaler.linear(width < 400 ? 1.35 : 1.0),
              ),
              child: Scaffold(body: SyncSetting(session: session)),
            ),
          ),
        );
        expect(find.text('书库主密码'), findsOneWidget);
        expect(find.text('未设置'), findsOneWidget);
        expect(find.text('连接云存储'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        for (final label in ['本地书库加密', '在此设备上记住密码']) {
          final tile = tester.widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, label),
          );
          expect(tile.value, isFalse);
          expect(tile.onChanged, isNotNull);
        }
        await _tap(tester, '本地书库加密');
        expect(find.text('加密本地书库'), findsOneWidget);
        expect(find.byType(TextFormField), findsNWidgets(2));
        expect(
          tester
              .widgetList<EditableText>(find.byType(EditableText))
              .every((f) => f.obscureText),
          isTrue,
        );
        await tester.enterText(find.byType(TextFormField).first, password);
        await tester.enterText(
          find.byType(TextFormField).last,
          'wrong-confirmation',
        );
        await _tap(tester, '下次启动加密');
        expect(find.textContaining('两次输入'), findsOneWidget);
        await _tap(tester, '取消');
        expect(library.configured, isFalse);
        expect(store.writes, 0);
        await tester.runAsync(
          () => session.unlockMaster(password, protect: true),
        );
        await tester.pumpAndSettle();
        expect(find.text('已解锁'), findsOneWidget);
        expect(find.textContaining('当前文件仍为明文'), findsOneWidget);
        await _tap(tester, '连接云存储');
        expect(find.text('使用已解锁的书库主密码'), findsOneWidget);
        expect(find.byType(TextFormField), findsNothing);
        await _tap(tester, '配置云存储');
        expect(find.byType(TextField), findsNothing);
        await tester.runAsync(session.cancelLibraryChange);
        await tester.pumpAndSettle();
        expect(find.text('撤销'), findsNothing);
        expect(library.mode, LibraryMode.plain);
        expect(session.hasMaster, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'launch gate allows offline unlock after device permission is denied; wrong password never starts reader',
    (tester) async {
      final key = PasswordCipher(password);
      addTearDown(key.dispose);
      await tester.runAsync(() async {
        await library.bind(key);
        await library.request(key, true);
        await library.open(key);
        library.close();
      });
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: LibraryGate(
                session: session,
                openDevice: () async => false,
                onReady: () async {
                  opened++;
                },
              ),
            ),
          ),
        ),
      );
      // The pre-initialized session's future belongs to the real IO zone.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(find.textContaining('未授权'), findsOneWidget);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(opened, 0);
      Future<void> submit(String input) async {
        await tester.enterText(find.byType(TextFormField), input);
        final button = tester.widget<FilledButton>(find.byType(FilledButton));
        await tester.runAsync(() async {
          await (button.onPressed as Future<void> Function())();
        });
        await tester.pumpAndSettle();
      }

      await submit('wrong-password');
      expect(opened, 0);
      expect(find.textContaining('本机书库密钥记录未通过验证'), findsOneWidget);
      expect(find.textContaining('主密码不正确'), findsNothing);
      expect(library.databaseKey, isNull);
      await submit(password);
      expect(opened, 1);
      expect(library.databaseKey, isNotNull);
      expect(store.writes, 0);
    },
  );

  testWidgets(
    'scheduled backup requires unlock, cancelling leaves existing schedule untouched',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: BackupSchedulePage(session, local: true)),
      );
      await _tap(tester, '立即备份');
      expect(find.text('设置书库主密码'), findsOneWidget);
      await _tap(tester, '取消');
      await tester.drag(find.byType(ListView), const Offset(0, 450));
      await tester.pumpAndSettle();
      await _tap(tester, '自动备份到本机');
      expect(find.text('设置书库主密码'), findsOneWidget);
      await _tap(tester, '取消');
      expect(session.localSchedule.timing.enabled, isFalse);
      expect(library.configured, isFalse);
      expect(store.writes, 0);
    },
  );

  testWidgets('older archive import asks for one masked password only', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: BackupPasswordDialog(retry: true)),
      ),
    );
    expect(find.byType(TextFormField), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).obscureText,
      isTrue,
    );
    expect(find.textContaining('仅用于本次导入'), findsOneWidget);
  });
}
