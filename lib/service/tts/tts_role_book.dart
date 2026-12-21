import 'dart:convert';

import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// One book and one voice catalogue. Store only the cast, in the same database
/// as the book, so it follows the library's lock, encryption and deletion.
class TtsRoleBook extends ChangeNotifier {
  TtsRoleBook(this.bookId, this.bookKey, this.serviceId, {this._database});

  final int bookId;
  final String bookKey;
  final String serviceId;
  final Database? _database;
  Database? _initialized;

  static const _table = 'tb_tts_roles';
  // Names describe the book. Voice IDs belong to a specific TTS engine.
  static const _links = 'tb_tts_aliases';
  static const _edits = 'tb_tts_speaker_edits';
  static const _scope = 'book_key = ? AND service = ?';
  List<Object> get _args => [bookKey, serviceId];

  Future<Database> _open() async {
    final db = _database ?? await DBHelper().database;
    if (identical(db, _initialized)) return db;
    await db.execute('''
      CREATE TABLE IF NOT EXISTS tb_tts_roles (
        book_id INTEGER NOT NULL,
        book_key TEXT NOT NULL,
        service TEXT NOT NULL,
        name TEXT NOT NULL,
        auto_voice TEXT,
        auto_prompt TEXT NOT NULL DEFAULT '',
        rate REAL NOT NULL DEFAULT 1,
        pitch REAL NOT NULL DEFAULT 1,
        voice TEXT,
        prompt TEXT,
        PRIMARY KEY(book_key, service, name)
      )
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS delete_book_tts_roles
      AFTER DELETE ON tb_books BEGIN
        DELETE FROM tb_tts_roles WHERE book_id = OLD.id;
      END
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS tb_tts_aliases (
        book_id INTEGER NOT NULL,
        book_key TEXT NOT NULL,
        name TEXT NOT NULL,
        target TEXT NOT NULL,
        PRIMARY KEY(book_key, name)
      )
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS delete_book_tts_aliases
      AFTER DELETE ON tb_books BEGIN
        DELETE FROM tb_tts_aliases WHERE book_id = OLD.id;
      END
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS tb_tts_speaker_edits (
        book_id INTEGER NOT NULL,
        book_key TEXT NOT NULL,
        location TEXT NOT NULL,
        start_offset INTEGER NOT NULL,
        end_offset INTEGER NOT NULL,
        guessed TEXT NOT NULL,
        speaker TEXT NOT NULL,
        cue TEXT,
        preceding TEXT NOT NULL,
        PRIMARY KEY(book_key, location, start_offset, end_offset)
      )
    ''');
    await db.execute('''
      CREATE TRIGGER IF NOT EXISTS delete_book_tts_edits
      AFTER DELETE ON tb_books BEGIN
        DELETE FROM tb_tts_speaker_edits WHERE book_id = OLD.id;
      END
    ''');
    _initialized = db;
    return db;
  }

  Future<Map<String, String>> _aliases(DatabaseExecutor db) async => {
    for (final row in await db.query(
      _links,
      where: 'book_key = ?',
      whereArgs: [bookKey],
      orderBy: 'rowid',
    ))
      row['name'] as String: row['target'] as String,
  };

  void _link(Batch batch, String name, String target) {
    batch.insert(_links, {
      'book_id': bookId,
      'book_key': bookKey,
      'name': name,
      'target': target,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<TtsRoleProfile>> load() async {
    final db = await _open();
    final (rows, links) = await db.transaction(
      (tx) async => (
        await tx.query(
          _table,
          where: _scope,
          whereArgs: _args,
          orderBy: 'rowid',
        ),
        await _aliases(tx),
      ),
    );
    final groups = <String, Set<String>>{};
    for (final MapEntry(key: name, value: target) in links.entries) {
      final members = groups.putIfAbsent(target, () => {});
      if (name != target) members.add(name);
    }
    final visible = {
      for (final row in rows)
        if ((links[row['name']] ?? row['name']) == row['name'])
          row['name'] as String: row,
    };
    return [
      for (final MapEntry(key: name, value: row) in visible.entries)
        TtsRoleProfile(
          name,
          aliases: groups[name] ?? const {},
          pinned: links[name] == name,
          autoVoice: row['auto_voice'] as String?,
          autoPrompt: row['auto_prompt'] as String,
          rate: (row['rate'] as num).toDouble(),
          pitch: (row['pitch'] as num).toDouble(),
          voiceOverride: row['voice'] as String?,
          promptOverride: row['prompt'] as String?,
        ),
      // A different engine may already know the person. Assign an available
      // voice from the current catalogue when they first speak here.
      for (final name in groups.keys.where(
        (name) => !visible.containsKey(name),
      ))
        TtsRoleProfile(
          name,
          aliases: groups[name]!,
          pinned: links[name] == name,
          hasVoiceProfile: false,
        ),
    ];
  }

  Map<String, Object?> _row(TtsRoleProfile role) => {
    'book_id': bookId,
    'book_key': bookKey,
    'service': serviceId,
    'name': role.name,
    'auto_voice': role.autoVoice,
    'auto_prompt': role.autoPrompt,
    'rate': role.rate,
    'pitch': role.pitch,
  };

  Future<List<TtsSpeakerEdit>> loadEdits() async {
    final db = await _open();
    final rows = await db.query(
      _edits,
      where: 'book_key = ?',
      whereArgs: [bookKey],
      orderBy: 'rowid',
    );
    return [
      for (final row in rows)
        TtsSpeakerEdit(
          location: row['location'] as String,
          start: row['start_offset'] as int,
          end: row['end_offset'] as int,
          guessed: row['guessed'] as String,
          speaker: row['speaker'] as String,
          cue: row['cue'] as String?,
          before: (jsonDecode(row['preceding'] as String) as List)
              .cast<String>(),
        ),
    ];
  }

  Future<void> saveEdit(TtsSpeakerEdit edit, TtsRoleProfile role) async {
    final db = await _open();
    final batch = db.batch();
    if (role.name != narratorRole) {
      batch.insert(
        _table,
        _row(role),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    // Without a stable position, keep the correction in the active cast only.
    // Matching by sentence text alone would corrupt repeated dialogue.
    if (edit.location != null) {
      batch.insert(_edits, {
        'book_id': bookId,
        'book_key': bookKey,
        'location': edit.location,
        'start_offset': edit.start,
        'end_offset': edit.end,
        'guessed': edit.guessed,
        'speaker': edit.speaker,
        'cue': edit.cue,
        'preceding': jsonEncode(edit.before),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    notifyListeners();
  }

  /// In-flight analysis may finish after an edit. It can only insert new
  /// roles or supply a missing direction, never overwrite a user's choices.
  Future<void> remember(
    Iterable<TtsRoleProfile> roles, {
    Map<String, String> aliases = const {},
  }) async {
    if (roles.isEmpty && aliases.isEmpty) return;
    final db = await _open();
    await db.transaction((tx) async {
      final batch = tx.batch();
      if (aliases.isNotEmpty) {
        final links = await _aliases(tx);
        final protected = {
          ...links.keys,
          ...links.values,
          for (final row in await tx.query(
            _table,
            columns: ['name'],
            where: 'book_key = ? AND (voice IS NOT NULL OR prompt IS NOT NULL)',
            whereArgs: [bookKey],
          ))
            row['name'] as String,
        };
        for (final MapEntry(key: name, value: target) in aliases.entries) {
          if (!validRoleName(name) ||
              !validRoleName(target) ||
              protected.contains(name) ||
              aliases.containsKey(target) ||
              (links[target] ?? target) != target) {
            continue;
          }
          _link(batch, name, target);
        }
      }
      for (final role in roles) {
        batch.insert(
          _table,
          _row(role),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        if (role.autoPrompt.isNotEmpty) {
          batch.update(
            _table,
            {
              'auto_prompt': role.autoPrompt,
              'rate': role.rate,
              'pitch': role.pitch,
            },
            where: "$_scope AND name = ? AND auto_prompt = ''",
            whereArgs: [..._args, role.name],
          );
        }
      }
      await batch.commit(noResult: true);
    });
    notifyListeners();
  }

  /// Keep all links one hop from their primary name. Never discard the old
  /// voice rows: a split restores each service's original settings.
  Future<void> editAliases(
    String target, {
    required Set<String> add,
    required Set<String> split,
  }) async {
    if (!validRoleName(target) ||
        add.contains(target) ||
        split.contains(target) ||
        add.intersection(split).isNotEmpty ||
        ![...add, ...split].every(validRoleName)) {
      throw const FormatException('Invalid role names');
    }
    if (add.isEmpty && split.isEmpty) return;
    final db = await _open();
    await db.transaction((tx) async {
      final links = await _aliases(tx);
      if ((links[target] ?? target) != target ||
          split.any((name) => links[name] != target)) {
        throw StateError('The cast has changed');
      }
      final batch = tx.batch();
      // Self links are explicit identities. An AI reply must never rejoin
      // someone the reader has split off, including after a restart.
      _link(batch, target, target);
      for (final name in split) {
        _link(batch, name, name);
      }
      for (final name in add) {
        _link(batch, name, target);
      }
      for (final MapEntry(key: name, value: parent) in links.entries) {
        if (parent != name && add.contains(parent)) _link(batch, name, target);
      }
      await batch.commit(noResult: true);
    });
    notifyListeners();
  }

  Future<void> save(TtsRoleProfile role) async {
    final db = await _open();
    final batch = db.batch();
    // A character explicitly created or edited by the reader must remain a
    // primary name even if an automatic merge completed during the edit.
    if (role.name != narratorRole) _link(batch, role.name, role.name);
    batch.insert(
      _table,
      _row(role),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    batch.update(
      _table,
      {'voice': role.voiceOverride, 'prompt': role.promptOverride},
      where: '$_scope AND name = ?',
      whereArgs: [..._args, role.name],
    );
    await batch.commit(noResult: true);
    notifyListeners();
  }

  Future<void> remove(String name) async {
    final db = await _open();
    final batch = db.batch();
    batch.delete(
      _table,
      where: '$_scope AND name = ?',
      whereArgs: [..._args, name],
    );
    batch.delete(
      _links,
      where: 'book_key = ? AND target = ?',
      whereArgs: [bookKey, name],
    );
    batch.delete(
      _edits,
      where: 'book_key = ? AND speaker = ?',
      whereArgs: [bookKey, name],
    );
    await batch.commit(noResult: true);
    notifyListeners();
  }
}
