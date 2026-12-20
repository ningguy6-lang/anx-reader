import 'package:crypto/crypto.dart';

import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../enums/chart_mode.dart';

typedef TimeRow = Map<String, Object?>;

class TimePeriod {
  final String? start, end;
  const TimePeriod._(this.start, this.end);
  static String day(DateTime d) => d.toIso8601String().substring(0, 10);
  factory TimePeriod.forView(DateTime date, ChartMode mode, bool single) {
    final y = date.year, m = date.month;
    if (single) return TimePeriod._(day(date), day(date));
    final d = DateTime(y, m, date.day - date.weekday + 1);
    return switch (mode) {
      ChartMode.week => TimePeriod._(
        day(d),
        day(DateTime(d.year, d.month, d.day + 6)),
      ),
      ChartMode.month => TimePeriod._(
        day(DateTime(y, m)),
        day(DateTime(y, m + 1, 0)),
      ),
      ChartMode.year => TimePeriod._(
        day(DateTime(y)),
        day(DateTime(y, 12, 31)),
      ),
      ChartMode.heatmap => const TimePeriod._(null, null),
    };
  }
  String? get condition =>
      start == null ? null : 'DATE(date) BETWEEN DATE(?) AND DATE(?)';
  List<String>? get args => start == null ? null : [start!, end!];
}

class TimeEdit {
  TimeEdit._(this.bookId, this.path, this.period, this.rows);
  final int bookId;
  final String path;
  final TimePeriod period;
  final List<TimeRow> rows;
  int get seconds => rows.fold(0, (s, r) => s + (r['reading_time'] as int));
  static Future<TimeEdit> preview(
    DatabaseExecutor db,
    int id,
    String path,
    TimePeriod period,
  ) async {
    final rows = await db.rawQuery(
      'SELECT t.id,t.book_id,t.date,t.reading_time FROM tb_reading_time t WHERE t.book_id=? AND EXISTS (SELECT 1 FROM tb_books b WHERE b.id=t.book_id AND file_path=? AND is_deleted=0) ${period.condition == null ? "" : "AND ${period.condition}"} ORDER BY t.id',
      [id, path, ...?period.args],
    );
    if (rows.isEmpty) throw StateError('stale range');
    return TimeEdit._(id, path, period, rows);
  }

  Future<String> commit(Database db) => db.transaction((tx) async {
    final current = await preview(tx, bookId, path, period);
    if (jsonEncode(current.rows) != jsonEncode(rows)) {
      throw StateError('stale range');
    }
    return ReadingTrash.remove(tx, rows, local: true);
  });
}

/// Local only. No trash tables or row IDs enter the synchronized projection.
class ReadingTrash {
  static const table = 'reading_trash';
  static const retention = Duration(days: 7);
  static int get now => DateTime.now().millisecondsSinceEpoch;
  static Future<bool> exists(DatabaseExecutor tx) async => (await tx.rawQuery(
    "SELECT 1 FROM sqlite_master WHERE type='table' AND name='reading_trash'",
  )).isNotEmpty;
  static Future<void> clear(DatabaseExecutor tx) async {
    if (await exists(tx)) await tx.delete(table);
    if (await _hasDeletions(tx)) await tx.delete(_deletions);
  }

  static Future<void> _prepare(DatabaseExecutor tx) async {
    await tx.execute(
      'CREATE TABLE IF NOT EXISTS reading_trash(op TEXT,book_id INTEGER,path TEXT,date TEXT,seconds INTEGER,expires INTEGER,local INTEGER,PRIMARY KEY(op,date))',
    );
    await tx.delete(table, where: 'expires<=?', whereArgs: [now]);
  }

  // Undo expires independently of a device being online. Keep only a receipt
  // for the exact removed version, without retaining its time for restoration.
  static const _deletions = 'reading_deletions';
  static Future<bool> _hasDeletions(DatabaseExecutor tx) async =>
      (await tx.rawQuery(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",
        [_deletions],
      )).isNotEmpty;
  static Future<List<TimeRow>> pending(DatabaseExecutor tx) async {
    if (!await _hasDeletions(tx)) return [];
    return tx.rawQuery(
      'SELECT r.book_id,r.date,r.fingerprint FROM reading_deletions r JOIN tb_books b ON b.id=r.book_id AND b.file_path=r.path WHERE b.is_deleted=0 ORDER BY r.rowid',
    );
  }

  static Future<String> remove(
    DatabaseExecutor tx,
    List<TimeRow> rows, {
    required bool local,
  }) async {
    await _prepare(tx);
    final rnd = Random.secure();
    final op = base64Url.encode(List.generate(16, (_) => rnd.nextInt(256)));
    final expires = now + retention.inMilliseconds;
    if (local) {
      await tx.execute(
        'CREATE TABLE IF NOT EXISTS reading_deletions(op TEXT,book_id INTEGER,path TEXT,date TEXT,fingerprint TEXT,PRIMARY KEY(book_id,date))',
      );
    }
    final id = rows.first['book_id'];
    final book = (await tx.query(
      'tb_books',
      columns: ['file_path'],
      where: 'id=? AND is_deleted=0',
      whereArgs: [id],
    )).single;
    for (final r in rows) {
      if (r['book_id'] != id || r['date'] == null) {
        throw StateError('invalid record');
      }
      await tx.insert(table, {
        'op': op,
        'book_id': id,
        'path': book['file_path'],
        'date': r['date'],
        'seconds': r['reading_time'],
        'expires': expires,
        'local': local ? 1 : 0,
      });
      if (local) {
        final value = {'date': r['date'], 'seconds': r['reading_time']};
        final fingerprint = sha256
            .convert(utf8.encode(jsonEncode(value)))
            .toString();
        await tx.insert(_deletions, {
          'op': op,
          'book_id': id,
          'path': book['file_path'],
          'date': r['date'],
          'fingerprint': fingerprint,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      final count = await tx.delete(
        'tb_reading_time',
        where: 'id=? AND book_id=? AND date=? AND reading_time=?',
        whereArgs: [r['id'], id, r['date'], r['reading_time']],
      );
      if (count != 1) throw StateError('concurrent edit');
    }
    return op;
  }

  static Future<List<TimeRow>> list(Database db) => db.transaction((tx) async {
    if (!await exists(tx)) return <TimeRow>[];
    await _prepare(tx);
    return tx.rawQuery(
      'SELECT op,b.title,MIN(date) AS first_day,MAX(date) AS last_day,SUM(seconds) AS seconds FROM reading_trash r JOIN tb_books b ON b.id=r.book_id AND b.file_path=r.path WHERE b.is_deleted=0 GROUP BY op ORDER BY MAX(expires) DESC',
    );
  });
  static Future<void> undo(Database db, String op) =>
      db.transaction((tx) async {
        final rows = await tx.rawQuery(
          'SELECT r.* FROM reading_trash r JOIN tb_books b ON b.id=r.book_id AND b.file_path=r.path WHERE b.is_deleted=0 AND op=? AND expires>?',
          [op, now],
        );
        if (rows.isEmpty) throw StateError('expired');
        for (final r in rows) {
          final args = [r['book_id'], r['date']];
          final current = await tx.query(
            'tb_reading_time',
            where: 'book_id=? AND DATE(date)=DATE(?)',
            whereArgs: args,
          );
          if (current.isEmpty) {
            await tx.insert('tb_reading_time', {
              'book_id': args.first,
              'date': args.last,
              'reading_time': r['seconds'],
            });
          } else {
            // Local reading since the removal is additive. Remote replacements
            // invalidate the undo entry at the same time as their write.
            if (current.single['date'] != args.last) {
              throw StateError('changed date');
            }
            if (await tx.rawUpdate(
                  'UPDATE tb_reading_time SET reading_time=reading_time+? WHERE id=?',
                  [r['seconds'], current.single['id']],
                ) !=
                1) {
              throw StateError('stale');
            }
          }
        }
        if (await _hasDeletions(tx)) {
          await tx.delete(_deletions, where: 'op=?', whereArgs: [op]);
        }
        await tx.delete(table, where: 'op=?', whereArgs: [op]);
      });
  static Future<void> replaced(
    DatabaseExecutor tx,
    Object? book,
    Object? day,
  ) async {
    if (await _hasDeletions(tx)) {
      await tx.delete(
        _deletions,
        where: 'book_id=? AND date=?',
        whereArgs: [book, day],
      );
    }
    if (await exists(tx)) {
      await tx.delete(
        table,
        where: 'book_id=? AND date=?',
        whereArgs: [book, day],
      );
    }
  }
}
