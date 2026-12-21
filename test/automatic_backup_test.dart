import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/page/settings_page/backup_schedule.dart';
import 'package:anx_reader/service/backup/local_backup.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault_cipher.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'local_backup_test.dart' show library, addBook, overwrite, merge;
import 'vault_session_test.dart' show TestStore;

class _Recorder extends LocalHistory {
  _Recorder()
    : super(
        () async => throw StateError('fixture'),
        TestStore(),
        master: () => throw StateError('fixture'),
      );
  Completer<void>? hold;
  bool fail = false;
  int runs = 0;
  @override
  Future<LocalResult> capture(int keep) async {
    runs++;
    await hold?.future;
    if (fail) throw VaultFailure('磁盘不可用');
    return (created: true, skipped: 0);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  testWidgets(
    'first commit anchors five minutes, a change during a run starts its own window',
    (tester) async {
      final clock = tester.binding.clock.now;
      final recorder = _Recorder();
      final vault = VaultSession(
        TestStore(),
        history: recorder,
        clock: clock,
        preferences: () => prefs,
      );
      addTearDown(vault.dispose);
      await vault.startAutomation();
      vault.schedule();
      await tester.pump(const Duration(minutes: 10));
      expect(recorder.runs, 0);
      await vault.configureTiming(
        local: true,
        timing: const BackupTiming(enabled: true, triggers: {}),
      );
      await tester.pump();
      expect(recorder.runs, 1);
      vault.schedule();
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(minutes: 1));
        vault.schedule();
      }
      expect(recorder.runs, 1);
      recorder.hold = Completer<void>();
      await tester.pump(const Duration(minutes: 1));
      expect(recorder.runs, 2);
      vault.schedule();
      await tester.pump(const Duration(minutes: 1));
      recorder.hold!.complete();
      await tester.pump();
      await tester.pump(const Duration(minutes: 4));
      expect(recorder.runs, 3);
      await tester.pump(const Duration(hours: 3));
      expect(recorder.runs, 3);
      expect(vault.localSchedule.pending, false);
      expect(vault.account, isNull);
    },
  );

  testWidgets(
    'outstanding edits survive restart, overdue timers resume and settings stay local',
    (tester) async {
      final recorder = _Recorder();
      VaultSession make() => VaultSession(
        TestStore(),
        history: recorder,
        clock: tester.binding.clock.now,
        preferences: () => prefs,
      );
      final first = make();
      await first.startAutomation();
      await first.configureTiming(
        local: true,
        timing: const BackupTiming(
          enabled: true,
          delay: 10,
          keep: 3,
          triggers: {},
        ),
      );
      await tester.pump();
      first.schedule();
      await tester.pump(const Duration(minutes: 3));
      first.dispose();
      final second = make();
      await second.startAutomation();
      expect(second.localSchedule.timing.keep, 3);
      expect(second.cloudSchedule.timing.delay, 5);
      await tester.pump(const Duration(minutes: 6));
      expect(recorder.runs, 1);
      await tester.pump(const Duration(minutes: 1));
      expect(recorder.runs, 2);
      second.schedule();
      second.dispose();
      await tester.pump(const Duration(minutes: 20));
      final third = make();
      addTearDown(third.dispose);
      await third.startAutomation();
      await tester.pump();
      expect(recorder.runs, 3);
      third.schedule();
      await third.configureTiming(
        local: true,
        timing: third.localSchedule.timing.copyWith(enabled: false),
      );
      await tester.pump(const Duration(hours: 1));
      expect(recorder.runs, 3);
      expect(prefs.getKeys(), {'backup.local.v1'});
    },
  );

  testWidgets(
    'fixed checks and app/book events can run independently, backup operations serialize',
    (tester) async {
      final recorder = _Recorder();
      final vault = VaultSession(
        TestStore(),
        history: recorder,
        clock: tester.binding.clock.now,
      );
      addTearDown(vault.dispose);
      await vault.startAutomation();
      await vault.configureTiming(
        local: true,
        timing: const BackupTiming(
          enabled: true,
          delay: -1,
          interval: 15,
          triggers: {BackupTrigger.openBook},
        ),
      );
      await tester.pump();
      vault.event(BackupTrigger.closeBook);
      vault.event(BackupTrigger.startup);
      vault.event(BackupTrigger.foreground);
      vault.schedule();
      await tester.pump(const Duration(minutes: 14));
      expect(recorder.runs, 1);
      final gate = Completer<void>();
      final operation = vault.withBackup(() => gate.future);
      await tester.pump();
      await tester.pump(const Duration(minutes: 1));
      expect(recorder.runs, 1);
      vault.event(BackupTrigger.openBook);
      gate.complete();
      await operation;
      await tester.pump();
      expect(recorder.runs, 2);
      vault.event(BackupTrigger.openBook);
      vault.event(BackupTrigger.openBook);
      await tester.pump();
      expect(recorder.runs, 3);
      await tester.pump(const Duration(minutes: 15));
      expect(recorder.runs, 4);
      await vault.configureTiming(
        local: true,
        timing: const BackupTiming(enabled: true, delay: 0, triggers: {}),
      );
      recorder.fail = true;
      vault.schedule();
      await tester.pump();
      expect(vault.backupMessage, contains('磁盘'));
      await tester.pump(const Duration(days: 1));
      expect(recorder.runs, 5);
      recorder.fail = false;
      vault.schedule();
      await tester.pump();
      expect(recorder.runs, 6);
    },
  );

  testWidgets(
    'cloud reads respect the chosen triggers and manual sync consumes the queued edit',
    (tester) async {
      final store = TestStore();
      await tester.runAsync(() async {
        final seed = VaultSession(
          store,
          runner: (account, token, cipher, previous, existing) async {
            await cipher.call(true, [1], randomBytes(24), randomBytes(8));
            return (
              digest: 'v1',
              version: 1,
              count: 1,
              conflicts: 0,
              conditional: false,
              missingCovers: 0,
            );
          },
        );
        await seed.setRemember(true);
        await seed.synchronize(
          endpoint: const VaultAccount.webdav(
            address: 'https://example.test/',
            user: 'demo',
          ),
          appToken: 'token',
          password: 'demo-example-123',
        );
        seed.dispose();
      });
      var calls = 0;
      final vault = VaultSession(
        store,
        clock: tester.binding.clock.now,
        preferences: () => prefs,
        runner: (account, token, cipher, previous, existing) async {
          calls++;
          return (
            digest: 'v1',
            version: 1,
            count: 1,
            conflicts: 0,
            conditional: false,
            missingCovers: 0,
          );
        },
      );
      addTearDown(vault.dispose);
      await vault.initialize();
      await vault.configureTiming(
        local: false,
        timing: const BackupTiming(
          enabled: true,
          triggers: {BackupTrigger.closeBook},
        ),
      );
      await vault.startAutomation();
      vault.event(BackupTrigger.openBook);
      await tester.pump();
      expect(calls, 0);
      vault.schedule();
      await tester.pump(const Duration(minutes: 4));
      vault.schedule();
      await tester.pump(const Duration(minutes: 1));
      expect(calls, 1);
      vault.schedule();
      await vault.synchronize();
      await tester.pump(const Duration(minutes: 10));
      expect(calls, 2);
      vault.event(BackupTrigger.closeBook);
      await tester.pump();
      expect(calls, 3);
      vault.schedule();
      await vault.setAuto(false);
      vault.event(BackupTrigger.closeBook);
      await tester.pump(const Duration(hours: 1));
      expect(calls, 3);
      expect(prefs.getString('backup.cloud.v1'), isNot(contains('demo')));
      await vault.synchronize();
      expect(calls, 4);
      await vault.setAuto(true);
      vault.schedule();
      await vault.lock();
      await tester.pump(const Duration(minutes: 6));
      expect(calls, 4);
    },
  );

  testWidgets(
    'compact timing page edits persist and are independent of cloud',
    (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final vault = VaultSession(
        TestStore(),
        history: _Recorder(),
        preferences: () => prefs,
      );
      addTearDown(vault.dispose);
      await vault.startAutomation();
      await tester.pumpWidget(
        MaterialApp(home: BackupSchedulePage(vault, local: true)),
      );
      await tester.tap(find.text('自动备份到本机'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('5 分钟后'));
      await tester.tap(find.text('5 分钟后'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('立即').last);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('打开书籍时'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('打开书籍时'));
      await tester.pumpAndSettle();
      expect(vault.localSchedule.timing.delay, 0);
      expect(
        vault.localSchedule.timing.triggers,
        contains(BackupTrigger.openBook),
      );
      expect(vault.cloudSchedule.timing.delay, 5);
      expect(jsonDecode(prefs.getString('backup.local.v1')!)['delay'], 0);
      await tester.pumpWidget(
        MaterialApp(home: BackupSchedulePage(vault, local: false)),
      );
      await tester.pumpAndSettle();
      expect(find.text('云端同步时机'), findsOneWidget);
      expect(find.text('自动同步'), findsOneWidget);
    },
  );

  group('local snapshots', () {
    late Directory tmp;
    late LocalBackup books;
    late TestStore keys;
    late LocalHistory history;
    late VaultCipher key;
    late DateTime time;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('auto-backup-');
      addTearDown(() => tmp.delete(recursive: true));
      books = await library(tmp, 'one');
      await addBook(books, 'private-title');
      await addBook(books, 'not-downloaded', missing: true);
      keys = TestStore();
      key = await VaultCipher.temporary();
      addTearDown(key.dispose);
      time = DateTime.utc(2026, 1, 1);
      history = LocalHistory(
        () async => books,
        keys,
        master: key.copy,
        clock: () => time = time.add(const Duration(minutes: 1)),
      );
    });
    List<File> bodies() =>
        Directory('${books.root.path}/local-history-v1')
            .listSync()
            .whereType<File>()
            .where((e) => e.path.contains('/send-'))
            .toList();
    test('Mac history uses the master in its own folder without creating another device secret', () async {
      await history.capture(3);
      final oldPoint = (await history.list()).single;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const auth = MethodChannel('anx/credentials');
      const local = MethodChannel('anx/history-device');
      var attempts = 0;
      String? record;
      messenger.setMockMethodCallHandler(auth, (call) async {
        expect(call.method, 'open');
        attempts++;
        return true;
      });
      messenger.setMockMethodCallHandler(local, (call) async {
        if (call.method == 'read') return record;
        expect(call.method, 'write');
        record = call.arguments as String;
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(auth, null);
        messenger.setMockMethodCallHandler(local, null);
      });
      expect(await SystemDeviceStore.openSession(), isTrue);
      final mac = LocalHistory(
        () async => books,
        const SystemDeviceStore.localHistory(),
        master: key.copy,
      );
      expect(await mac.list(), isEmpty);
      expect((await mac.capture(3)).created, isTrue);
      expect((await mac.list()).single.id, isNot(oldPoint.id));
      expect((await history.list()).single.id, oldPoint.id);
      expect(record, isNull);
      expect(keys.data, isNull);
      expect(await SystemDeviceStore.openSession(), isTrue);
      expect(attempts, 1);
    }, skip: !Platform.isMacOS);

    test('unchanged content reuses encrypted originals across restarts, trims only old versions and restores', () async {
      expect(await history.list(), isEmpty);
      expect(keys.data, isNull);
      expect(await history.capture(3), (created: true, skipped: 1));
      final bytes = await bodies().single.readAsBytes();
      expect(latin1.decode(bytes), isNot(contains('private-title')));
      expect(await history.capture(3), (created: false, skipped: 1));
      final first = (await history.list()).single;
      for (var i = 1; i <= 4; i++) {
        await books.db.update('tb_books', {'reading_percentage': i / 10});
        expect((await history.capture(3)).created, true);
      }
      final restarted = LocalHistory(() async => books, keys, master: key.copy);
      final versions = await restarted.list();
      expect(versions, hasLength(3));
      expect(versions.first.info.books, 1);
      expect(versions.first.info.skipped, 1);
      expect(await bodies().single.readAsBytes(), bytes);
      expect(keys.writes, 0);
      await expectLater(
        restarted.restore(first.id, overwrite),
        throwsA(isA<VaultFailure>()),
      );
      expect(
        await restarted.restore(versions.last.id, (_) async => null),
        isNull,
      );
      expect(
        (await books.db.query('tb_books')).first['reading_percentage'],
        .4,
      );
      expect(
        await restarted.restore(versions.last.id, overwrite),
        RestoreMode.replace,
      );
      final row = (await books.db.query('tb_books')).single;
      expect(row['reading_percentage'], .2);
      expect(
        await bookFile(books.books, row['file_path'] as String).readAsString(),
        'private-title',
      );
      expect(
        await restarted.restore(versions.first.id, merge),
        RestoreMode.merge,
      );
      expect(
        (await books.db.query('tb_books')).single['reading_percentage'],
        .2,
      );
    });
    test('damaged data and lost secure key never overwrite local content or regenerate a key', () async {
      await history.capture(5);
      final point = (await history.list()).single;
      final data = await bodies().single.readAsBytes();
      data.last ^= 1;
      await bodies().single.writeAsBytes(data, flush: true);
      await expectLater(
        history.restore(point.id, overwrite),
        throwsA(isA<VaultFailure>()),
      );
      expect(await books.db.query('tb_books'), hasLength(2));
      final otherKey = await VaultCipher.temporary();
      addTearDown(otherKey.dispose);
      final locked = LocalHistory(
        () async => books,
        keys,
        master: otherKey.copy,
      );
      await expectLater(locked.capture(5), throwsA(isA<VaultFailure>()));
      expect(keys.writes, 0);
      expect(await bodies().single.readAsBytes(), data);
    });
    test('emptying shelf retains a recoverable copy and unused blobs expire only with their last reference', () async {
      await history.capture(3);
      final initial = (await history.list()).single;
      await books.db.update('tb_books', {'is_deleted': 1});
      expect((await history.capture(3)).created, false);
      expect((await history.list()).single.id, initial.id);
      await addBook(books, 'other');
      await history.capture(3);
      expect(bodies(), hasLength(2));
      for (final value in [.7, .8]) {
        await books.db.update('tb_books', {'reading_percentage': value});
        await history.capture(3);
      }
      expect(bodies(), hasLength(1));
      expect((await history.list()).length, 3);
    });
  });
}
