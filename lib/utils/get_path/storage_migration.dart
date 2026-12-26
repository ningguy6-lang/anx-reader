import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/local_library/database.dart';
import 'package:anx_reader/service/vault/vault_cipher.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

const _pendingKey = 'pendingStorageMigration';
const _dbFileName = 'app_database.db';
const _dataFolders = [
  'file',
  'cover',
  'font',
  'bgimg',
  'vault-v1',
  'local-history-v1',
];
const _requiredTables = ['tb_books', 'tb_notes'];

/// The path switch is queued as a single record. The live reader continues
/// using the old path up until shutdown, including for any subsequent writes.
class StorageMigrationRequest {
  const StorageMigrationRequest._(this.source, this.destination, this.id);

  final String source;
  final String destination;
  final String id;
  String get libraryPath => p.join(destination, 'Anx Reader Vault Library $id');

  static Future<StorageMigrationRequest> create(
    String source,
    String destination,
  ) async {
    final resolvedSource = await Directory(source).resolveSymbolicLinks();
    final resolvedDestination = await Directory(destination)
        .resolveSymbolicLinks();
    if (p.equals(resolvedSource, resolvedDestination) ||
        p.isWithin(resolvedSource, resolvedDestination)) {
      throw const FileSystemException(
        'Destination overlaps the source library',
      );
    }
    return StorageMigrationRequest._(
      resolvedSource,
      resolvedDestination,
      const Uuid().v4(),
    );
  }

  String encode() => jsonEncode({
    'version': 1,
    'source': source,
    'destination': destination,
    'id': id,
  });

  static StorageMigrationRequest decode(String raw) {
    final value = jsonDecode(raw);
    if (value is! Map || value['version'] != 1) {
      throw const FormatException('Invalid storage migration request');
    }
    final source = value['source'];
    final destination = value['destination'];
    final id = value['id'];
    if (source is! String ||
        !p.isAbsolute(source) ||
        destination is! String ||
        !p.isAbsolute(destination) ||
        id is! String ||
        !RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
        ).hasMatch(id)) {
      throw const FormatException('Invalid storage migration paths');
    }
    return StorageMigrationRequest._(source, destination, id);
  }
}

bool get hasPendingStorageMigration => Prefs().prefs.containsKey(_pendingKey);

Future<void> queueStorageMigration(String source, String destination) async {
  if (hasPendingStorageMigration) return;
  final request = await StorageMigrationRequest.create(source, destination);
  if (!await Prefs().prefs.setString(_pendingKey, request.encode())) {
    throw StateError('Could not record the storage migration');
  }
}

enum StorageMigrationStartup { none, switched, failed }

StorageMigrationStartup storageMigrationStartup = StorageMigrationStartup.none;

RandomAccessFile? _windowsStorageSessionLock;
bool _ownsMigrationLock = false;

/// An open Windows reader holds a shared lock. Migration needs exclusivity,
/// so other current reader instances cannot keep writing the old library.
Future<void> initialiseWindowsStorageSession() async {
  if (_windowsStorageSessionLock != null) return;
  RandomAccessFile? lock;
  try {
    final root = Directory(await getDefaultStoragePath());
    await root.create(recursive: true);
    lock = await File(p.join(root.path, '.anx-reader-storage.lock'))
        .open(mode: FileMode.append);
    if (hasPendingStorageMigration) {
      try {
        await lock.lock(FileLock.exclusive, 0, 1);
        _ownsMigrationLock = true;
      } on FileSystemException {
        // Other readers are still using this library. Defer until next launch.
      }
    }
    if (!_ownsMigrationLock) await lock.lock(FileLock.blockingShared, 0, 1);
    await Prefs().prefs.reload();
    _windowsStorageSessionLock = lock;
  } catch (_) {
    _ownsMigrationLock = false;
    await lock?.close();
    rethrow;
  }
}

/// A protected library must pass the existing unlock gate before we can
/// verify the copied database. The reader has not opened it for use yet.
Future<bool> finishWindowsStorageMigration(VaultCipher? databaseKey) async {
  if (!_ownsMigrationLock) return false;
  final lock = _windowsStorageSessionLock!;
  try {
    await completePendingStorageMigration(databaseKey: databaseKey);
    return storageMigrationStartup == StorageMigrationStartup.switched;
  } finally {
    await lock.unlock(0, 1);
    await lock.lock(FileLock.blockingShared, 0, 1);
    _ownsMigrationLock = false;
  }
}

/// Runs only at Windows startup, before the app opens its own library. Never
/// deletes the source. Failed destinations and removable disks are safe to retry.
Future<void> completePendingStorageMigration({VaultCipher? databaseKey}) async {
  final prefs = Prefs().prefs;
  final raw = prefs.getString(_pendingKey);
  if (raw == null) return;
  try {
    final request = StorageMigrationRequest.decode(raw);
    final active = Prefs().customStoragePath ?? await getDefaultStoragePath();
    if (!p.equals(active, request.libraryPath)) {
      if (!p.equals(
        await Directory(active).resolveSymbolicLinks(),
        request.source,
      )) {
        throw StateError(
          'The active storage location no longer matches the request',
        );
      }
      await migrateStorageAtStartup(
        request,
        databaseKey: databaseKey,
        switchPath: (path) async {
          try {
            if (!await prefs.setString('customStoragePath', path)) {
              throw StateError('Could not save the new storage path');
            }
          } catch (_) {
            // SharedPreferences may update its memory cache even when a write
            // fails; restore the active path from persistent storage.
            await prefs.reload();
            rethrow;
          }
        },
      );
    }
    storageMigrationStartup = StorageMigrationStartup.switched;
  } catch (e) {
    // AnxLog is not available before initialising the data path.
    debugPrint('Storage migration did not switch paths: ${e.runtimeType}');
    storageMigrationStartup = StorageMigrationStartup.failed;
  } finally {
    try {
      await prefs.remove(_pendingKey);
    } catch (e) {
      debugPrint('Could not clear storage migration request: $e');
    }
  }
}

/// Copies and verifies in an app-owned staging directory, then publishes it via
/// a same-parent rename before persisting the path. A published but inactive
/// library is never assumed current after an interrupted preference write.
@visibleForTesting
Future<void> migrateStorageAtStartup(
  StorageMigrationRequest request, {
  required Future<void> Function(String path) switchPath,
  VaultCipher? databaseKey,
  Future<void> Function(String stagingPath)? beforeVerification,
}) async {
  final source = Directory(request.source);
  final destination = Directory(request.destination);
  if (!p.equals(await source.resolveSymbolicLinks(), request.source) ||
      !p.equals(
        await destination.resolveSymbolicLinks(),
        request.destination,
      ) ||
      p.equals(request.source, request.destination) ||
      p.isWithin(request.source, request.destination)) {
    throw const FileSystemException('Storage migration paths changed');
  }

  final finalPath = request.libraryPath;
  if (await FileSystemEntity.type(finalPath, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw const FileSystemException(
      'A previous copy still exists; source is unchanged',
    );
  }
  final staging = await destination.createTemp('.anx-migration-');
  var published = false;
  try {
    sqfliteFfiInit();
    final sourceDatabase = p.join(source.path, 'databases', _dbFileName);
    if (!p.isWithin(
      source.path,
      await File(sourceDatabase).resolveSymbolicLinks(),
    )) {
      throw const FileSystemException('Database is outside the source library');
    }
    final newDatabase = p.join(staging.path, 'databases', _dbFileName);
    await Directory(p.dirname(newDatabase)).create();
    final sourceDb = await _openForMigration(
      sourceDatabase,
      databaseKey,
      checkpoint: databaseKey != null,
    );
    try {
      final originalVersion = await _dataVersion(sourceDb);
      for (final name in _dataFolders) {
        final path = p.join(source.path, name);
        final kind = await FileSystemEntity.type(path, followLinks: false);
        if (kind == FileSystemEntityType.notFound) continue;
        if (kind != FileSystemEntityType.directory) {
          throw FileSystemException('Unexpected source library entry', path);
        }
        await _copyLibraryDirectory(
          Directory(path),
          Directory(p.join(staging.path, name)),
        );
      }
      final marker = File(p.join(source.path, 'library-key.v1'));
      final markerType = await FileSystemEntity.type(
        marker.path,
        followLinks: false,
      );
      final markerCopy = File(p.join(staging.path, 'library-key.v1'));
      if (markerType == FileSystemEntityType.file) {
        await _copyLibraryFile(marker, markerCopy);
      } else if (markerType != FileSystemEntityType.notFound ||
          databaseKey != null) {
        throw const FileSystemException(
          'Missing or invalid library key record',
        );
      }
      final log = File(p.join(source.path, 'anx_reader.log'));
      final logType = await FileSystemEntity.type(log.path, followLinks: false);
      if (logType == FileSystemEntityType.file) {
        await _copyLibraryFile(
          log,
          File(p.join(staging.path, 'anx_reader.log')),
        );
      }

      // SQLite creates one consistent snapshot, including committed WAL data.
      // Separate copies of .db/-wal/-shm do not provide this guarantee.
      if (databaseKey == null) {
        final escaped = newDatabase.replaceAll("'", "''");
        await sourceDb.execute("VACUUM INTO '$escaped'");
      } else {
        // Keep the SQLCipher file sealed. A plain VACUUM INTO destination
        // must never be used for this branch.
        final result = await sourceDb.rawQuery(
          'PRAGMA wal_checkpoint(TRUNCATE)',
        );
        if (result.single.values.first != 0) throw StateError('Database busy');
        await _copyLibraryFile(File(sourceDatabase), File(newDatabase));
      }
      await beforeVerification?.call(staging.path);
      if (markerType == FileSystemEntityType.file) {
        await _verifyCopy(marker, markerCopy);
      }
      await _validateDatabase(newDatabase, databaseKey);
      if (await _dataVersion(sourceDb) != originalVersion) {
        throw StateError('The source database changed during migration');
      }
      await staging.rename(finalPath);
      published = true;
      await switchPath(finalPath);
    } finally {
      await sourceDb.close();
    }
  } finally {
    if (!published) {
      try {
        if (await staging.exists()) await staging.delete(recursive: true);
      } catch (e) {
        debugPrint('Could not clean the migration staging directory: $e');
      }
    }
  }
}

Future<int> _dataVersion(Database db) async =>
    (await db.rawQuery('PRAGMA data_version')).single.values.single as int;

Future<Database> _openForMigration(
  String path,
  VaultCipher? key, {
  bool checkpoint = false,
}) async {
  if (!await File(path).exists()) throw StateError('Missing library database');
  return databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      readOnly: !checkpoint,
      singleInstance: false,
      onConfigure: key == null
          ? null
          : (db) => configureLibraryDatabase(db, key),
    ),
  );
}

Future<void> _validateDatabase(String path, VaultCipher? key) async {
  final db = await _openForMigration(path, key);
  try {
    if (key != null &&
        (await db.rawQuery('PRAGMA cipher_integrity_check')).isNotEmpty) {
      throw StateError('The sealed database failed verification');
    }
    final check = await db.rawQuery('PRAGMA quick_check');
    if (check.length != 1 || check.single.values.single != 'ok') {
      throw StateError('The copied library failed SQLite verification');
    }
    final tables = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    )).map((row) => row['name']);
    if (!_requiredTables.every(tables.contains)) {
      throw StateError('The copied database is not an Anx Reader library');
    }
  } finally {
    await db.close();
  }
}

Future<void> _copyLibraryDirectory(
  Directory source,
  Directory destination,
) async {
  await destination.create();
  await for (final entry in source.list(followLinks: false)) {
    final target = p.join(destination.path, p.basename(entry.path));
    if (entry is Directory) {
      await _copyLibraryDirectory(entry, Directory(target));
    } else if (entry is File) {
      await _copyLibraryFile(entry, File(target));
    } else {
      throw FileSystemException(
        'Cannot migrate a linked library entry',
        entry.path,
      );
    }
  }
}

Future<void> _copyLibraryFile(File source, File destination) async {
  final before = await source.stat();
  await source.copy(destination.path);
  final after = await source.stat();
  if (before.modified != after.modified ||
      before.size != after.size ||
      await destination.length() != before.size) {
    throw FileSystemException(
      'Library file changed while copying',
      source.path,
    );
  }
}

Future<void> _verifyCopy(File original, File copy) async {
  final expected = await sha256.bind(original.openRead()).first;
  if (await sha256.bind(copy.openRead()).first != expected) {
    throw StateError('The copied library record did not match');
  }
}

Future<bool> isDirectoryEmpty(String path) async {
  final dir = Directory(path);
  return !await dir.exists() || await dir.list().isEmpty;
}

Future<String> getDefaultStoragePath() async =>
    (await getApplicationSupportDirectory()).path;
