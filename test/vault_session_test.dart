import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:anx_reader/widgets/bookshelf/sync_button.dart';
import 'package:crypto/crypto.dart';

import 'vault_test.dart' show Memory, note;

class TestStore implements DeviceStore {
  String? data;
  bool writeFails = false, deleteFails = false;
  int writes = 0;
  @override
  Future<String?> read() async => data;
  @override
  Future<void> write(String value) async {
    if (writeFails) throw StateError('unavailable');
    data = value;
    writes++;
  }

  @override
  Future<void> delete() async {
    if (deleteFails) throw StateError('locked');
    data = null;
  }
}

void main() {
  const endpoint = VaultAccount.webdav(
    address: 'https://example.org/dav/',
    user: 'reader',
  );
  const password = 'A!private-secret-01';
  const next = 'A!private-secret-02';
  const token = 'app-specific-login';
  late Directory tmp;
  late Memory remote;
  late TestStore store;
  late int requests;
  late bool empty;
  late String content;
  final sessions = <VaultSession>[];
  late Completer<void>? blocker;
  VaultSession make(String name) {
    final session = VaultSession(
      store,
      runner: (account, credential, cipher, previous, existing) async {
        requests++;
        if (credential != token || account != endpoint) {
          throw DavAuthorizationFailure();
        }
        await blocker?.future;
        return Vault(remote, Directory('${tmp.path}/$name'), cipher.call).run(
          upload: empty ? {} : note(content),
          previousLocal: previous?.call,
          requireExisting: existing,
        );
      },
    );
    sessions.add(session);
    return session;
  }

  Future<void> connect(VaultSession session, [String pass = password]) =>
      session.synchronize(endpoint: endpoint, appToken: token, password: pass);

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('vault-device-');
    remote = Memory();
    store = TestStore();
    requests = 0;
    empty = false;
    content = 'original';
    blocker = null;
  });
  tearDown(() async {
    for (final session in sessions) {
      session.dispose();
    }
    sessions.clear();
    await tmp.delete(recursive: true);
  });

  test('a pending journal can fail before DAV even with the correct cloud password', () async {
    remote.interrupt = true;
    await connect(make('pending'), next);
    final local = File('${tmp.path}/pending/state');
    final original = await local.readAsBytes();
    remote.interrupt = false;
    await connect(make('creator'));
    final probes = remote.probes;
    final reads = remote.requests;
    final head = remote.files['head']!;

    final retry = make('pending');
    await connect(retry);
    expect(retry.message, contains('本机同步记录未通过验证'));
    expect(retry.message, isNot(contains('云端')));
    expect(await local.readAsBytes(), original);
    await local.writeAsBytes(original.sublist(0, original.length - 1));
    final truncated = make('pending');
    await connect(truncated);
    expect(truncated.message, contains('本机同步记录长度异常'));
    expect(truncated.needsPassword, isFalse);
    expect(remote.probes, probes);
    expect(remote.requests, reads);
    expect(remote.files['head'], head);
  });

  test(
    'cloud catalog verification is distinct from DAV login refusal',
    () async {
      await connect(make('creator'));
      final reader = make('reader');
      await reader.synchronize(
        endpoint: endpoint,
        appToken: 'other-app-credential',
        password: password,
      );
      expect(reader.message, contains('WebDAV 登录失败 (401)'));
      expect(reader.message, isNot(contains('书库主密码')));
      await connect(reader, next);
      expect(reader.message, contains('云端书库主目录未通过验证'));
      expect(reader.message, isNot(contains('密码不正确')));
      expect(reader.message, isNot(contains('WebDAV')));
      expect(reader.account, isNull);
    },
  );

  test('one unverified branch identifies its position without disclosing remote names', () async {
    await connect(make('creator'));
    for (final pass in [password, next]) {
      final other = Memory()..cas = false;
      final cipher = PasswordCipher(pass);
      addTearDown(cipher.dispose);
      final dir = Directory('${tmp.path}/branch-${remote.files.length}');
      await Vault(other, dir, cipher.call).run(upload: note('private note'));
      remote.files.addAll(other.files);
    }
    final logs = <String>[];
    final subscription = AnxLog.log.onRecord.listen((r) => logs.add(r.message));
    addTearDown(subscription.cancel);
    final reader = make('new');
    final before = Map.of(remote.files);
    await connect(reader);
    expect(reader.message, contains('云端分支记录（第 2 份）未通过验证'));
    expect(reader.message, contains('云端主目录已通过验证'));
    expect(
      logs,
      containsAllInOrder([
        'Vault openHead 0',
        'Vault openBranch 0',
        'Vault openBranch 0',
        'Vault unlockFailed 0',
      ]),
    );
    for (final secret in [
      password,
      next,
      token,
      'private note',
      endpoint.address,
      ...remote.files.keys.where((s) => s.startsWith('branch-')),
    ]) {
      expect([reader.message, ...logs].join(), isNot(contains(secret)));
    }
    expect(remote.files, before);
    expect(reader.account, isNull);
  });

  test('a web page from DAV pauses sync without a password prompt and survives restart', () async {
    final reader = make('saved');
    await reader.setRemember(true);
    await connect(reader);
    final head = remote.files['head']!;
    remote.files['head'] = (
      bytes: utf8.encode('<!DOCTYPE html><html>private response data</html>'),
      tag: null,
    );
    final notices = <String>[];
    reader.onPaused = notices.add;
    expect(await reader.synchronize(automatic: true), isFalse);
    expect(reader.message, contains('读取云端书库主目录时收到了网页'));
    expect(reader.message, isNot(contains('密码')));
    expect(store.data, isNot(contains('private response data')));
    expect(notices.single, reader.message);
    final resumed = make('saved');
    await resumed.initialize();
    expect(resumed.message, reader.message);
    expect(resumed.paused, isTrue);
    expect(resumed.needsPassword, isFalse);
    remote.files['head'] = head;
    expect(await resumed.synchronize(), isTrue, reason: resumed.message);
    expect(resumed.paused, isFalse);
  });

  test(
    'malformed cloud files report format and length before authentication',
    () async {
      await connect(make('creator'));
      final head = remote.files['head']!;
      final reader = make('new');
      for (final (bytes, problem) in [
        (<int>[], '长度异常'),
        (head.bytes.sublist(0, head.bytes.length - 1), '长度异常'),
        (List<int>.of(head.bytes)..[24] = 0, '加密格式无法识别'),
      ]) {
        remote.files['head'] = (bytes: bytes, tag: null);
        await connect(reader);
        expect(reader.message, contains('云端书库主目录'));
        expect(reader.message, contains(problem));
        expect(reader.message, isNot(contains('密码')));
        expect(reader.needsPassword, isFalse);
        expect(reader.account, isNull);
      }
    },
  );

  test(
    'failed saved credentials are identified before any network operation',
    () async {
      final reader = make('reader');
      await reader.setRemember(true);
      await connect(reader);
      final data = jsonDecode(store.data!) as Map;
      final sealed = base64Decode(data['access']);
      sealed.last ^= 1;
      data['access'] = base64Encode(sealed);
      store.data = jsonEncode(data);
      final resumed = make('reader');
      await resumed.synchronize(automatic: true);
      expect(requests, 1);
      expect(resumed.paused, isTrue);
      expect(resumed.message, contains('本机保存的网盘登录凭据未通过验证'));
      expect(resumed.needsPassword, isFalse);
      expect(resumed.message, isNot(contains('书库主密码')));
    },
  );

  test(
    'a readable catalog with missing entries reports a format problem',
    () async {
      final cipher = PasswordCipher(password);
      addTearDown(cipher.dispose);
      final data = utf8.encode('{"version":1}');
      final payload = Uint8List(4096)..setAll(4, data);
      ByteData.sublistView(payload).setUint32(0, data.length);
      remote.files['head'] = (
        bytes: await vaultFrame(cipher.call, 'head', payload, seal: true),
        tag: null,
      );
      final reader = make('new');
      await connect(reader);
      expect(reader.message, contains('云端书库主目录已通过解密验证，但记录格式异常'));
      expect(reader.needsPassword, isFalse);
      expect(reader.account, isNull);
    },
  );

  test('older paused sessions retain the unlock prompt on upgrade', () async {
    final reader = make('old');
    await reader.setRemember(true);
    await connect(reader);
    final record = jsonDecode(store.data!) as Map;
    record['paused'] = true;
    record['pauseReason'] = VaultSession.reenter;
    record.remove('needsPassword');
    store.data = jsonEncode(record);
    final resumed = make('old');
    await resumed.initialize();
    expect(resumed.needsPassword, isTrue);
    expect(resumed.paused, isTrue);
    expect(await resumed.synchronize(password: password), isTrue);
    expect(resumed.needsPassword, isFalse);
    expect(resumed.unlocked, isTrue);
  });

  test('public HTTP needs approval for the exact WebDAV account', () async {
    final session = make('public-http');
    final prompts = <String>[];
    Future<bool> attempt(String address, {bool approve = false}) =>
        session.synchronize(
          endpoint: VaultAccount.webdav(address: address, user: 'reader'),
          appToken: token,
          password: password,
          confirmHttp: (origin) async {
            prompts.add(origin);
            return approve;
          },
        );
    expect(await attempt('http://reader:pass@example.org/dav'), isFalse);
    expect(session.message, contains('用户名和密码请单独填写'));
    expect(prompts, isEmpty);
    const address = 'http://example.org:8080/dav';
    expect(await attempt(address), isFalse);
    expect(prompts, ['http://example.org:8080']);
    expect(requests, 0);
    // The fake server only accepts the HTTPS fixture. A failed first
    // connection must not authorize a later attempt.
    expect(await attempt(address, approve: true), isFalse);
    expect(requests, 1);
    expect(session.account, isNull);
    expect(await attempt(address), isFalse);
    expect(prompts, hasLength(3));
    expect(requests, 1);
  });

  test('original import only reuses an unlocked WebDAV endpoint', () async {
    final session = make('source');
    await expectLater(
      session.openOriginalSource(),
      throwsA(isA<VaultFailure>()),
    );
    await connect(session);
    final before = store.data, writes = store.writes;
    final source = (await session.openOriginalSource())!;
    addTearDown(source.close);
    expect(source.closed, isFalse);
    expect(store.writes, writes);
    expect(store.data, before);
    expect(session.account, endpoint);
    expect(requests, 1);
    await session.lock();
    expect(source.closed, isTrue);
    await expectLater(source.databases(), throwsA(isA<VaultFailure>()));
    await expectLater(
      session.openOriginalSource(),
      throwsA(isA<VaultFailure>()),
    );
  });

  test('verify first, then store derived keys only, restore, switch to memory and lock', () async {
    final first = make('first');
    await first.setRemember(true);
    await connect(first);
    expect(first.unlocked, isTrue, reason: first.message);
    expect(store.data, isNot(contains(password)));
    expect(store.data, isNot(contains(token)));
    expect(store.data, isNot(contains(base64.encode(utf8.encode(password)))));
    final original = remote.files['head'];
    store = TestStore();
    final phone = make('phone');
    await phone.setRemember(true);
    empty = true;
    await connect(phone, next);
    expect(phone.unlocked, isFalse);
    expect(store.writes, 0);
    expect(remote.files['head'], original);
    await connect(phone);
    expect(phone.unlocked, isTrue, reason: phone.message);
    expect(store.writes, 1);
    final resumed = make('phone');
    await resumed.synchronize(automatic: true);
    expect(resumed.message, '同步完成');
    expect(resumed.unlocked, isTrue);
    expect(resumed.remember, isTrue);
    await resumed.setRemember(false);
    final flags = store.data;
    expect(jsonDecode(flags!), {'version': 1, 'remember': false, 'auto': true});
    await resumed.synchronize();
    expect(resumed.message, '同步完成');
    expect(store.data, flags);
    final restart = make('phone');
    await restart.initialize();
    expect(restart.unlocked, isFalse);
    expect(restart.remember, isFalse);
    await resumed.setRemember(true);
    expect(store.data, isNotNull);
    await resumed.lock();
    expect(store.data, isNull);
    expect(resumed.remember, isFalse);
    final before = requests;
    await resumed.synchronize(automatic: true);
    await resumed.synchronize();
    expect(requests, before);
    expect(remote.files['head'], original);
  });
  Future<void> rotateHead() async {
    final original = remote.files['head']!;
    final oldCipher = PasswordCipher(password),
        newCipher = PasswordCipher(next);
    addTearDown(oldCipher.dispose);
    addTearDown(newCipher.dispose);
    final aad = utf8.encode('anx-vault/v1/head');
    final plain = await oldCipher.call(
      false,
      original.bytes.sublist(24),
      Uint8List.fromList(original.bytes.take(24).toList()),
      aad,
    );
    final nonce = randomBytes(24);
    remote.files['head'] = (
      bytes: [...nonce, ...await newCipher.call(true, plain, nonce, aad)],
      tag: '"rotated"',
    );
  }

  test('an updated remote password pauses once across restarts and verified re-entry resumes', () async {
    final session = make('phone');
    await session.setRemember(true);
    await connect(session);
    await rotateHead();
    final rotated = remote.files['head']!;
    final local = File('${tmp.path}/phone/state');
    final before = await local.readAsBytes();
    content = 'local edit after remote rotation';
    int notices = 0;
    session.onPaused = (_) => notices++;
    await session.synchronize(automatic: true);
    expect(session.paused, isTrue, reason: session.message);
    expect(session.message, contains('云端书库主目录'));
    expect(session.message, contains('重新输入书库主密码'));
    expect(notices, 1);
    final count = requests;
    final restart = make('phone');
    await restart.synchronize(automatic: true);
    await session.synchronize(automatic: true);
    expect(restart.paused, isTrue);
    expect(restart.message, session.message);
    expect(restart.needsPassword, isTrue);
    expect(requests, count);
    expect(await local.readAsBytes(), before);
    await restart.synchronize(password: 'Wrong-secret999');
    expect(restart.paused, isTrue);
    expect(remote.files['head'], rotated);
    expect(await local.readAsBytes(), before);
    await restart.synchronize(password: next);
    expect(restart.unlocked, isTrue, reason: restart.message);
    final fresh = make('phone');
    await fresh.synchronize(automatic: true);
    expect(fresh.message, '同步完成');
    expect(store.data, isNot(contains(next)));
    final newCipher = PasswordCipher(next);
    addTearDown(newCipher.dispose);
    final reader = Vault(
      remote,
      Directory('${tmp.path}/reader'),
      newCipher.call,
    );
    expect((await reader.run()).count, 2);
  });
  test(
    'no duplicate runs, automatic opt-out, unavailable storage, failed delete',
    () async {
      final session = make('first');
      await session.setRemember(true);
      await connect(session);
      await session.setAuto(false);
      final resumed = make('first');
      await resumed.synchronize(automatic: true);
      expect(requests, 1);
      await resumed.setAuto(true);
      blocker = Completer<void>();
      final running = resumed.synchronize(automatic: true);
      await Future<void>.delayed(Duration.zero);
      await resumed.synchronize(automatic: true);
      expect(requests, 2);
      blocker!.complete();
      await running;
      store.deleteFails = true;
      await resumed.lock();
      expect(resumed.unlocked, isFalse);
      expect(resumed.message, contains('删除失败'));
      store.deleteFails = false;
      await resumed.lock();
      expect(store.data, isNull);
      store.writeFails = true;
      await resumed.setRemember(true);
      await connect(resumed);
      expect(resumed.remember, isFalse);
      expect(resumed.unlocked, isTrue);
      expect(store.data, isNull);
    },
  );
  test('default login stays in memory until the user opts in', () async {
    final session = make('first');
    await session.initialize();
    expect(session.remember, isFalse);
    await connect(session);
    await session.synchronize(automatic: true);
    expect(session.message, '同步完成');
    expect(store.data, isNull);
    expect(store.writes, 0);
    expect(requests, 2);
    final fresh = make('first');
    await fresh.synchronize(automatic: true);
    expect(fresh.unlocked, isFalse);
    expect(fresh.remember, isFalse);
    expect(requests, 2);
    await session.setRemember(true);
    expect(store.writes, 1);
    final restored = make('first');
    await restored.initialize();
    expect(restored.remember, isTrue);
    expect(restored.unlocked, isTrue);
  });

  test('interrupted book upload survives a remote password change', () async {
    final dir = Directory('${tmp.path}/pending');
    final old = PasswordCipher(password);
    final replacement = PasswordCipher(next);
    addTearDown(old.dispose);
    addTearDown(replacement.dispose);
    final before = Vault(remote, dir, old.call);
    await before.run(upload: note('saved'));
    old.forgetPassword();
    final file = await File('${tmp.path}/book.epub').writeAsBytes([1, 2, 3, 4]);
    final hash = sha256.convert(await file.readAsBytes());
    final library = {
      ...note('saved'),
      'book/$hash': (
        value: <String, dynamic>{'title': 'book', 'size': 4, 'format': '.epub'},
        file: file,
      ),
    };
    remote.interrupt = true;
    await expectLater(
      before.run(upload: library),
      throwsA(isA<VaultFailure>()),
    );
    remote.interrupt = false;
    final orphan = remote.files.keys.firstWhere((e) => e != 'head');
    final oldBlock = remote.files[orphan];
    await rotateHead();
    final rotated = Vault(remote, dir, replacement.call);
    final result = await rotated.run(
      upload: library,
      previousLocal: old.call,
      requireExisting: true,
    );
    expect(result.count, 2);
    expect(remote.files[orphan], oldBlock);
    final fresh = PasswordCipher(next);
    addTearDown(fresh.dispose);
    final check = await Vault(
      remote,
      Directory('${tmp.path}/other'),
      fresh.call,
    ).run();
    expect(check.digest, result.digest);
  });

  testWidgets(
    'shelf sync uses the unlocked vault, retries a local race then a network loss, refreshes once',
    (tester) async {
      await tester.runAsync(() async {
        final seed = make('shelf');
        await seed.setRemember(true);
        await connect(seed);
      });
      var count = 0, refresh = 0;
      final session = VaultSession(
        store,
        runner: (account, credential, cipher, previous, existing) async {
          count++;
          if (count == 2) throw VaultRetry('local edit');
          if (count == 3) throw const SocketException('offline');
          return (
            version: 1,
            digest: 'digest',
            conflicts: 0,
            count: 1,
            missingCovers: 0,
            conditional: true,
          );
        },
      )..onSynced = () => refresh++;
      sessions.add(session);
      await session.initialize();
      expect(session.unlocked, isTrue);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SyncButton(session: session)),
        ),
      );
      await tester.tap(find.byTooltip('加密同步'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('立即同步'));
      await tester.pumpAndSettle();
      expect(count, 1);
      expect(refresh, 1);
      await session.synchronize(automatic: true);
      expect(session.message, contains('local edit'));
      expect(session.paused, isFalse);
      await tester.pump(const Duration(seconds: 5));
      expect(count, 3);
      expect(session.unlocked, isTrue);
      await tester.pump(const Duration(seconds: 30));
      expect(count, 4);
      expect(refresh, 2);
      await tester.pump(const Duration(minutes: 5));
      expect(count, 4);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('missing remote history cannot recreate a connected vault', () async {
    final session = make('existing');
    await connect(session);
    remote.files.clear();
    await session.synchronize(automatic: true);
    expect(session.paused, isTrue);
    expect(remote.files, isEmpty);
    final attempts = requests;
    await session.synchronize(automatic: true);
    expect(requests, attempts);
  });
}
