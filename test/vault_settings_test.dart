import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/widgets/bookshelf/vault_book_actions.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anx_reader/page/settings_page/sync.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'vault_session_test.dart' show TestStore;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
  });

  testWidgets(
    'cloud verification can be skipped once, permanently or re-enabled',
    (tester) async {
      final session = VaultSession(TestStore());
      addTearDown(session.dispose);
      await session.initialize();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SyncSetting(session: session)),
        ),
      );
      final context = tester.element(find.byType(SyncSetting));
      Future<BookAction?> select(String label) async {
        final result = confirmLocalRemoval(context, 'Test');
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        return result;
      }

      expect(await select('取消'), isNull);
      expect(await select('核验后删除'), BookAction.removeVerified);
      expect(await select('本次跳过核验并删除'), BookAction.removeOffline);
      expect(Prefs().askBeforeRemovingLocalBook, true);
      expect(await select('以后都不核验并删除'), BookAction.removeOffline);
      await Prefs().initPrefs();
      expect(Prefs().askBeforeRemovingLocalBook, false);
      expect(await select('仅删除本地文件'), BookAction.removeOffline);
      await session.setAuto(false);
      await tester.pumpAndSettle();
      final toggle = find.text('删除本地文件前询问是否核验云端副本');
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(Prefs().askBeforeRemovingLocalBook, true);
      expect(await select('核验后删除'), BookAction.removeVerified);
    },
  );

  test(
    'passwords allow exactly visible ASCII without whitespace, 12 to 128 bytes',
    () {
      for (var code = 0; code <= 127; code++) {
        final input = 'Abcd1234!~xy${String.fromCharCode(code)}';
        expect(
          passwordError(input) == null,
          code >= 0x21 && code <= 0x7e,
          reason: 'ASCII $code',
        );
      }
      expect(passwordError('a' * 11), isNotNull);
      expect(passwordError('!' * 12), isNull);
      expect(passwordError('~' * 128), isNull);
      expect(passwordError('A' * 129), isNotNull);
      for (final illegal in [
        ' ',
        '\t',
        '\n',
        '\r',
        '中',
        'é',
        '😀',
        'Ａ',
        '！',
        '　',
        '\u200b',
        '\u00a0',
      ]) {
        for (final value in [
          '${illegal}MyPassword123',
          'My${illegal}Password123',
          'MyPassword123$illegal',
        ]) {
          expect(() => PasswordCipher(value), throwsA(isA<VaultFailure>()));
        }
      }
    },
  );
  testWidgets('sync validates the two masked passwords before connecting', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(920, 1050);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = VaultSession(TestStore());
    addTearDown(session.dispose);
    await session.initialize();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(body: SyncSetting(session: session)),
        ),
      ),
    );
    for (final label in ['WebDAV 地址', '用户名', 'WebDAV 密码', '加密密码', '确认加密密码']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('在此设备上记住密码'), findsOneWidget);
    expect(session.remember, isTrue);
    expect(find.text('自动同步'), findsOneWidget);
    await tester.tap(find.text('在此设备上记住密码'));
    await tester.pumpAndSettle();
    expect(session.remember, isFalse);
    expect(find.textContaining('第二台设备'), findsNothing);
    final fields = find.byType(TextFormField);
    expect(fields, findsNWidgets(2));
    final editable = find.descendant(
      of: fields,
      matching: find.byType(EditableText),
    );
    expect(
      tester.widgetList<EditableText>(editable).every((e) => e.obscureText),
      isTrue,
    );
    final button = find.widgetWithText(FilledButton, '立即同步');
    await tester.enterText(fields.first, '12345678901');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.textContaining('至少需要 12'), findsOneWidget);
    expect(find.text('请再次输入加密密码'), findsOneWidget);
    await tester.enterText(fields.first, 'a' * 129);
    await tester.pumpAndSettle();
    expect(find.textContaining('最多允许 128'), findsOneWidget);
    expect(
      tester.widget<EditableText>(editable.first).controller.text,
      '12345678901',
    );
    const good = 'Abcd1234!~xy';
    for (var i = 0; i < 2; i++) {
      await tester.enterText(fields.at(i), good);
      for (final invalid in [
        ' $good',
        '$good ',
        'Abcd 1234!~xy',
        '中$good',
        '$good😀',
        '$good！',
        '$good\t',
        '$good\u200b',
      ]) {
        await tester.enterText(fields.at(i), invalid);
        await tester.pumpAndSettle();
        expect(
          tester.widget<EditableText>(editable.at(i)).controller.text,
          good,
        );
        expect(find.textContaining('不能含空格'), findsOneWidget);
      }
      await tester.enterText(fields.at(i), '${good}1');
      await tester.pumpAndSettle();
      expect(find.textContaining('不能含空格'), findsNothing);
    }
    await tester.enterText(fields.first, good);
    await tester.enterText(fields.last, 'abcd1234!~xy');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('两次输入的加密密码不一致'), findsOneWidget);
    expect(find.textContaining('请填写 WebDAV'), findsNothing);
    await tester.enterText(fields.last, good);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.textContaining('请填写 WebDAV'), findsOneWidget);
    await tester.tap(find.byTooltip('显示加密密码'));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable.first).obscureText, isFalse);
    expect(tester.widget<EditableText>(editable.last).obscureText, isTrue);
  });

  testWidgets(
    'remembered session hides password fields and the lock button removes access',
    (tester) async {
      final store = TestStore();
      // Seed a real authenticated device record outside FakeAsync.
      await tester.runAsync(() async {
        final seed = VaultSession(
          store,
          runner: (account, token, cipher, previous, existing) async {
            await cipher.call(true, [1], randomBytes(24), randomBytes(8));
            return (
              digest: 'test',
              version: 1,
              count: 1,
              conflicts: 0,
              missingCovers: 0,
              conditional: true,
            );
          },
        );
        await seed.synchronize(
          endpoint: (address: 'https://example.test/', user: 'reader'),
          password: 'Vault-Password-01',
          appToken: 'app-token',
        );
        seed.dispose();
      });
      final restored = VaultSession(store);
      addTearDown(restored.dispose);
      await restored.initialize();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SyncSetting(session: restored)),
        ),
      );
      expect(find.byType(TextFormField), findsNothing);
      expect(find.text('reader'), findsOneWidget);
      await tester.tap(find.text('锁定并清除本机保存的密钥'));
      await tester.pumpAndSettle();
      expect(store.data, isNull);
      expect(find.byType(TextFormField), findsNWidgets(2));
      expect(find.text('reader'), findsNothing);
      expect(restored.unlocked, isFalse);
    },
  );
}
