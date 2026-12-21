import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault.dart';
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
  test('original import only reuses an unlocked WebDAV endpoint', () async {
    final session = make('source');
    await expectLater(
      session.openOriginalSource(),
      throwsA(isA<VaultFailure>()),
    );
    await connect(session);
    final before = store.data, writes = store.writes;
    final source = await session.openOriginalSource();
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
    expect(notices, 1);
    final count = requests;
    final restart = make('phone');
    await restart.synchronize(automatic: true);
    await session.synchronize(automatic: true);
    expect(restart.paused, isTrue);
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
