import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/widgets/bookshelf/vault_book_actions.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anx_reader/page/settings_page/sync.dart';
import 'package:anx_reader/page/settings_page/cloud_history.dart';
import 'package:anx_reader/page/settings_page/legacy_import.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:anx_reader/service/vault/cloud_store.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'vault_session_test.dart' show TestStore;
import 'vault_test.dart' show Memory;

class _HistorySession extends VaultSession {
  _HistorySession() : super(TestStore());
  BackupRetention saved = defaultRetention;
  @override
  Future<CloudHistory> versions() async =>
      (retention: saved, versions: <CloudVersion>[]);
  @override
  Future<void> setRetention(BackupRetention policy) async {
    saved = policy;
  }
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
  });

  testWidgets('history saves a shared rule only after confirmation', (
    tester,
  ) async {
    final session = _HistorySession();
    addTearDown(session.dispose);
    await tester.pumpWidget(MaterialApp(home: CloudHistoryPage(session)));
    await tester.pumpAndSettle();
    expect(find.text('10 次'), findsOneWidget);
    await tester.tap(find.text('按时间'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('90 天'));
    await tester.pumpAndSettle();
    for (final button in ['取消', '保存规则']) {
      await tester.ensureVisible(find.text('保存规则'));
      await tester.tap(find.text('保存规则'));
      await tester.pumpAndSettle();
      expect(session.saved, defaultRetention);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(button),
        ),
      );
      await tester.pumpAndSettle();
    }
    expect(session.saved, (mode: RetentionMode.days, value: 90));
    expect(find.text('已更新云端保留规则'), findsOneWidget);
  });
  testWidgets('search in backup preview retains exactly the selected book', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final chosen = showDialog<Set<String>>(
      context: tester.element(find.byType(Scaffold)),
      builder: (_) => RecoveryDialog([
        for (var i = 0; i < 6; i++)
          (
            hash: 'book$i',
            title: 'Story $i',
            original: true,
            notes: i,
            records: i + 1,
            bytes: 1048576,
          ),
      ]),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '确认恢复'))
          .onPressed,
      isNull,
    );
    await tester.enterText(find.byType(TextField), 'story 4');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Story 4'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(find.textContaining('已选 1 本'), findsOneWidget);
    await tester.tap(find.text('确认恢复'));
    await tester.pumpAndSettle();
    expect(await chosen, {'book4'});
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
  testWidgets(
    'WebDAV sync confirms HTTP before sending and preserves the encrypted library',
    (tester) async {
      tester.view.physicalSize = const Size(920, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final sent = <String>[];
      final session = VaultSession(
        TestStore(),
        runner: (account, credential, cipher, previous, existing) async {
          sent.add(account.address);
          throw VaultFailure('已到达测试服务器');
        },
      );
      addTearDown(session.dispose);
      await session.initialize();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SyncSetting(session: session)),
        ),
      );
      await tester.tap(find.text('连接云存储'));
      await tester.pumpAndSettle();
      Finder field(String label) => find.widgetWithText(TextField, label);
      const url = 'http://192.168.1.20:8080/dav/';
      await tester.enterText(field('WebDAV 地址'), url);
      await tester.enterText(field('用户名'), 'reader');
      await tester.enterText(field('WebDAV 密码'), 'dav-password');
      await tester.enterText(
        find.byType(TextFormField).first,
        'Library-Password01',
      );
      await tester.enterText(
        find.byType(TextFormField).last,
        'Library-Password01',
      );
      Future<void> submit() async {
        final button = find.widgetWithText(FilledButton, '立即同步');
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      for (final action in ['取消', '使用 HTTP 同步']) {
        await submit();
        expect(find.text('使用 HTTP 同步？'), findsOneWidget);
        expect(
          find.textContaining('http://192.168.1.20:8080\n'),
          findsOneWidget,
        );
        expect(find.textContaining('手动同步和自动同步'), findsOneWidget);
        expect(find.textContaining('书库数据仍会在本机加密后上传'), findsWidgets);
        expect(find.textContaining('原版书库中未加密的内容'), findsNothing);
        expect(sent, isEmpty);
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
      }
      expect(sent, [url]);
      await tester.enterText(field('WebDAV 地址'), 'https://example.org/dav');
      await submit();
      expect(find.byType(AlertDialog), findsNothing);
      expect(sent, [url, 'https://example.org/dav']);
    },
  );

  testWidgets(
    'Windows sync form displays the failed step below the sync button',
    (tester) async {
      tester.view.physicalSize = const Size(920, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final tmp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('vault-form-'),
      ))!;
      addTearDown(() => tmp.delete(recursive: true));
      final remote = Memory();
      final session = VaultSession(
        TestStore(),
        runner: (account, token, cipher, previous, existing) async {
          if (token != 'fixture') throw DavAuthorizationFailure(403);
          return Vault(remote, tmp, cipher.call).run(upload: {});
        },
      );
      addTearDown(session.dispose);
      await session.initialize();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SyncSetting(session: session)),
        ),
      );
      await tester.tap(find.text('连接云存储'));
      await tester.pumpAndSettle();
      Finder field(String label) => find.widgetWithText(TextField, label);
      await tester.enterText(field('WebDAV 地址'), 'https://example.org/dav/');
      await tester.enterText(field('用户名'), 'reader');
      for (final i in [0, 1]) {
        await tester.enterText(
          find.byType(TextFormField).at(i),
          'Sample-pass-12',
        );
      }
      final button = find.widgetWithText(FilledButton, '立即同步');
      Future<void> submit(String credential, String expected) async {
        await tester.enterText(field('WebDAV 密码'), credential);
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        final action = tester.widget<FilledButton>(button).onPressed!;
        await tester.runAsync(action as Future<void> Function());
        await tester.pumpAndSettle();
        final error = find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == session.message,
        );
        expect(error, findsOneWidget);
        expect(
          tester.getTopLeft(error).dy,
          greaterThan(tester.getBottomLeft(button).dy),
        );
        expect(session.message, contains(expected));
        expect(session.message, isNot(contains('密码不正确')));
        expect(session.needsPassword, isFalse);
      }

      await submit('denied', 'WebDAV 拒绝访问 (403)');
      remote.files['head'] = (bytes: '<html>Login</html>'.codeUnits, tag: null);
      await submit('fixture', '读取云端书库主目录时收到了网页');
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'original cloud import is separate and never replaces the current account',
    (tester) async {
      final session = VaultSession(TestStore());
      addTearDown(session.dispose);
      await session.initialize();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SyncSetting(session: session)),
        ),
      );
      await tester.ensureVisible(find.text(originalImportTitle));
      await tester.tap(find.text(originalImportTitle));
      await tester.pumpAndSettle();
      expect(find.text('连接原版 WebDAV'), findsOneWidget);
      expect(find.byType(TextFormField), findsNothing);
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(3));
      expect(tester.widget<TextField>(fields.last).obscureText, isTrue);
      await tester.enterText(fields.first, 'ftp://invalid.example');
      await tester.enterText(fields.at(1), 'name');
      await tester.enterText(fields.last, 'temporary');
      await tester.tap(find.text('读取原版书架'));
      await tester.pumpAndSettle();
      expect(find.textContaining('https:// 或 http://'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.enterText(fields.first, 'http://invalid.example:8080/dav');
      await tester.pumpAndSettle();
      expect(find.textContaining('文件本身的加密状态不变'), findsOneWidget);
      var attempts = 0;
      await HttpOverrides.runZoned(
        () async {
          for (final action in ['取消', '本次使用 HTTP']) {
            await tester.tap(find.text('读取原版书架'));
            await tester.pumpAndSettle();
            final dialog = find.byType(AlertDialog);
            expect(dialog, findsOneWidget);
            expect(
              find.textContaining('http://invalid.example:8080\n'),
              findsOneWidget,
            );
            expect(find.textContaining('已加密的文件仍是密文'), findsOneWidget);
            expect(find.textContaining('原版书库中未加密的内容'), findsOneWidget);
            expect(find.textContaining('公网建议使用 HTTPS'), findsOneWidget);
            expect(find.textContaining('正在查找原版书库'), findsNothing);
            expect(attempts, 0);
            await tester.tap(
              find.descendant(of: dialog, matching: find.text(action)),
            );
            await tester.pumpAndSettle();
            expect(dialog, findsNothing);
            expect(attempts, action == '取消' ? 0 : 1);
          }
        },
        createHttpClient: (_) {
          attempts++;
          throw const SocketException('test connection stopped');
        },
      );
      await tester.enterText(fields.first, 'https://invalid.example/dav');
      await tester.pumpAndSettle();
      expect(find.textContaining('文件本身的加密状态不变'), findsNothing);
      expect(session.account, isNull);
      expect(session.busy, isFalse);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('temporary'), findsNothing);
    },
  );

  testWidgets(
    'original bookshelf search and selection retain only requested data on a phone',
    (tester) async {
      tester.view.physicalSize = const Size(360, 620);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      (Set<int>, bool, bool)? chosen;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OriginalSelection(
              database: 'database7.db',
              skipped: 1,
              skippedNotes: 2,
              error: '',
              books: List.generate(
                20,
                (id) => (
                  id: id,
                  title: 'Book $id',
                  author: 'writer $id',
                  format: 'EPUB',
                  notes: 2,
                ),
              ),
              onChange: () {},
              onImport: (ids, notes, progress) =>
                  chosen = (ids, notes, progress),
            ),
          ),
        ),
      );
      await tester.tap(find.text('合并所选书籍（0）'));
      expect(chosen, isNull);
      await tester.tap(find.text('阅读进度和时长'));
      await tester.enterText(find.byType(TextField), 'writer 18');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('全选搜索结果'));
      await tester.tap(find.text('全选搜索结果'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(find.textContaining('已选 1 本'), findsOneWidget);
      await tester.tap(find.text('合并所选书籍（1）'));
      expect(chosen!.$1, {18});
      expect(chosen!.$2, isTrue);
      expect(chosen!.$3, isFalse);
      expect(tester.takeException(), isNull);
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
    expect(find.text('本地书库加密'), findsOneWidget);
    expect(find.text('WebDAV 地址'), findsNothing);
    await tester.tap(find.text('连接云存储'));
    await tester.pumpAndSettle();
    for (final label in ['WebDAV 地址', '用户名', 'WebDAV 密码', '确认书库主密码']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('在此设备上记住密码'), findsOneWidget);
    expect(session.remember, isFalse);
    expect(find.text('自动同步'), findsOneWidget);
    await tester.tap(find.text('在此设备上记住密码'));
    await tester.pumpAndSettle();
    expect(session.remember, isTrue);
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
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.textContaining('至少需要 12'), findsOneWidget);
    expect(find.text('请再次输入书库主密码'), findsOneWidget);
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
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('两次输入的书库主密码不一致'), findsOneWidget);
    expect(find.textContaining('请填写 WebDAV'), findsNothing);
    await tester.enterText(fields.last, good);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.textContaining('请填写 WebDAV'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('显示书库主密码'));
    await tester.tap(find.byTooltip('显示书库主密码'));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable.first).obscureText, isFalse);
    expect(tester.widget<EditableText>(editable.last).obscureText, isTrue);
  });

  testWidgets(
    'cloud provider picker sends only the selected credentials and resets drafts',
    (tester) async {
      tester.view.physicalSize = const Size(390, 848);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      VaultAccount? received;
      String? credential;
      final session = VaultSession(
        TestStore(),
        runner: (account, token, cipher, previous, existing) async {
          received = account;
          credential = token;
          throw VaultFailure('模拟中止');
        },
      );
      addTearDown(session.dispose);
      await session.initialize();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SyncSetting(session: session)),
        ),
      );
      await tester.ensureVisible(find.text('连接云存储'));
      await tester.tap(find.text('连接云存储'));
      await tester.pumpAndSettle();
      final picker = find.byType(DropdownButton<VaultBackend>);
      Future<void> choose(VaultBackend backend) async {
        await tester.ensureVisible(picker);
        await tester.pumpAndSettle();
        await tester.tap(picker);
        await tester.pumpAndSettle();
        await tester.tap(find.text(backend.label).last);
        await tester.pumpAndSettle();
      }

      Finder field(String label) => find.widgetWithText(TextField, label);
      await tester.enterText(field('WebDAV 密码'), 'dav-token');
      await choose(VaultBackend.s3);
      expect(find.text('WebDAV 地址'), findsNothing);
      expect(
        tester.widget<TextField>(field('Secret Access Key')).controller!.text,
        isEmpty,
      );
      for (final entry in {
        '存储桶名称': 'test-bucket',
        '区域（Region）': 'us-west-2',
        '目录前缀（可选）': '书架',
        'Access Key ID': 'test-key',
        'Secret Access Key': 'test-secret',
        'Session Token（临时凭据选填）': 'test-session',
      }.entries) {
        await tester.enterText(field(entry.key), entry.value);
      }
      for (final field in find.byType(TextFormField).evaluate().toList()) {
        await tester.enterText(find.byWidget(field.widget), 'MySecret-123456');
      }
      final button = find.widgetWithText(FilledButton, '立即同步');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(received?.backend, VaultBackend.s3);
      expect(
        received?.location,
        'https://test-bucket.s3.us-west-2.amazonaws.com/书架',
      );
      expect(
        credential,
        s3Credential('test-key', 'test-secret', 'test-session'),
      );
      await choose(VaultBackend.compatible);
      expect(find.text('使用路径样式'), findsOneWidget);
      expect(
        tester.widget<TextField>(field('Secret Access Key')).controller!.text,
        isEmpty,
      );
      await choose(VaultBackend.r2);
      expect(find.text('Cloudflare 账户 ID'), findsOneWidget);
      expect(find.text('区域（Region）'), findsNothing);
      await choose(VaultBackend.b2);
      expect(find.text('应用密钥（applicationKey）'), findsOneWidget);
      await choose(VaultBackend.azure);
      expect(tester.widget<TextField>(field('容器 SAS 令牌')).obscureText, isTrue);
      expect(find.text('存储桶名称'), findsNothing);
      await choose(VaultBackend.webdav);
      expect(
        tester.widget<TextField>(field('WebDAV 密码')).controller!.text,
        isEmpty,
      );
    },
  );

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
        await seed.setRemember(true);
        await seed.synchronize(
          endpoint: const VaultAccount.webdav(
            address: 'https://example.test/',
            user: 'reader',
          ),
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
      await tester.tap(find.text('更换存储或凭据'));
      await tester.pumpAndSettle();
      expect(find.text('云存储服务'), findsOneWidget);
      await tester.tap(find.text('取消切换'));
      await tester.pumpAndSettle();
      expect(restored.unlocked, isTrue);
      expect(find.byType(TextFormField), findsNothing);
      await tester.ensureVisible(find.text('锁定并清除本机保存的密钥'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('锁定并清除本机保存的密钥'));
      await tester.pumpAndSettle();
      expect(store.data, isNull);
      expect(find.byType(TextFormField), findsNothing);
      expect(find.text('连接云存储'), findsOneWidget);
      expect(find.text('reader'), findsNothing);
      expect(restored.unlocked, isFalse);
    },
  );
}
