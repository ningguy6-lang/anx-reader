import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

import '../vault/vault_cipher.dart';

const _invalid = '本地数据库未能通过加密或完整性检查。';

void _check(bool valid) {
  if (!valid) throw StateError(_invalid);
}

String _key(Uint8List key) {
  _check(key.length == 32);
  final hex = key.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '"x\'$hex\'"';
}

void checkCipherAvailable() {
  final db = sql.sqlite3.openInMemory();
  try {
    _check(db.select('PRAGMA cipher_version').isNotEmpty);
  } finally {
    db.close();
  }
}

void _verify(sql.Database db, bool encrypted) {
  _check(db.select('PRAGMA integrity_check').single.values.single == 'ok');
  _check(
    db.userVersion > 0 &&
        db
            .select(
              "SELECT 1 FROM sqlite_master WHERE type='table' AND name='tb_books'",
            )
            .isNotEmpty,
  );
  if (encrypted) {
    _check(
      db.select('PRAGMA cipher_status').single.values.single.toString() == '1',
    );
    _check(db.select('PRAGMA cipher_integrity_check').isEmpty);
  }
}

/// Called only during startup with the application database still closed.
/// Keep a full verified copy until the filesystem switch has completed.
Future<void> exportLibraryDatabase(
  String source,
  String destination,
  Uint8List key,
  bool protect,
) => Isolate.run(() {
  checkCipherAvailable();
  _check(File(source).existsSync() && !File(destination).existsSync());
  final db = sql.sqlite3.open(source, mode: sql.OpenMode.readWrite);
  final raw = _key(key);
  key.fillRange(0, key.length, 0);
  late int version;
  try {
    if (!protect) db.execute('PRAGMA key = $raw');
    db.execute('PRAGMA temp_store = MEMORY');
    _verify(db, !protect);
    _check(
      db.select('PRAGMA wal_checkpoint(TRUNCATE)').single.values.first == 0,
    );
    _check(
      db.select('PRAGMA journal_mode = DELETE').single.values.single ==
          'delete',
    );
    version = db.userVersion;
    File(destination).createSync(exclusive: true);
    db.execute('ATTACH DATABASE ? AS migrated KEY ?', [
      destination,
      protect ? raw.substring(1, raw.length - 1) : '',
    ]);
    db.select("SELECT sqlcipher_export('migrated')");
    db.execute('PRAGMA migrated.user_version = $version');
    // Opening a book fetches its annotations newest first. Avoid decrypting
    // every unrelated annotation page on each such lookup.
    if (protect &&
        db
            .select('PRAGMA migrated.table_info(tb_notes)')
            .map((r) => r['name'])
            .toSet()
            .containsAll(['book_id', 'update_time'])) {
      db.execute(
        'CREATE INDEX IF NOT EXISTS migrated.anx_notes_book_time '
        'ON tb_notes(book_id, update_time DESC)',
      );
    }
    if (db
        .select("SELECT 1 FROM sqlite_master WHERE name='sqlite_sequence'")
        .isNotEmpty) {
      db.execute('DELETE FROM migrated.sqlite_sequence');
      db.execute(
        'INSERT INTO migrated.sqlite_sequence SELECT * FROM main.sqlite_sequence',
      );
    }
    for (final row in db.select(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_stat%'",
    )) {
      final name = (row['name'] as String).replaceAll('"', '""');
      final table = '"$name"';
      _check(
        db
                .select(
                  'SELECT (SELECT count(*) FROM main.$table) = (SELECT count(*) FROM migrated.$table)',
                )
                .single
                .values
                .single ==
            1,
      );
      _check(
        db
            .select(
              'SELECT * FROM main.$table EXCEPT SELECT * FROM migrated.$table LIMIT 1',
            )
            .isEmpty,
      );
    }
    db.execute('DETACH DATABASE migrated');
  } catch (_, stack) {
    // SQL exceptions may contain the key statement.
    Error.throwWithStackTrace(StateError(_invalid), stack);
  } finally {
    db.close();
  }
  final copy = sql.sqlite3.open(destination, mode: sql.OpenMode.readOnly);
  try {
    if (protect) copy.execute('PRAGMA key = $raw');
    _verify(copy, protect);
    _check(copy.userVersion == version);
  } catch (_, stack) {
    Error.throwWithStackTrace(StateError(_invalid), stack);
  } finally {
    copy.close();
  }
});

Future<Database> openLibraryDatabase(
  String path,
  VaultCipher cipher,
  int version,
  OnDatabaseVersionChangeFn upgrade,
) async {
  _check(await File(path).exists() && await File(path).length() > 0);
  return databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: version,
      singleInstance: false,
      onConfigure: (db) => configureLibraryDatabase(db, cipher),
      onCreate: (_, _) async => throw StateError(_invalid),
      onUpgrade: upgrade,
    ),
  );
}

/// Used for both the live library and a sealed migration snapshot.
Future<void> configureLibraryDatabase(Database db, VaultCipher cipher) async {
  final bytes = cipher.copyForDevice();
  try {
    _check((await db.rawQuery('PRAGMA cipher_version')).isNotEmpty);
    await db.execute('PRAGMA key = ${_key(bytes)}');
    await db.execute('PRAGMA temp_store = MEMORY');
    _check(
      (await db.rawQuery(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='tb_books'",
      )).isNotEmpty,
    );
    _check(
      (await db.rawQuery('PRAGMA cipher_status')).single.values.single
              .toString() ==
          '1',
    );
    _check(await db.getVersion() > 0);
  } catch (_, stack) {
    Error.throwWithStackTrace(StateError(_invalid), stack);
  } finally {
    bytes.fillRange(0, bytes.length, 0);
  }
}
