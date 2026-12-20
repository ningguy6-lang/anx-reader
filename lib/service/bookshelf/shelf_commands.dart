import 'dart:convert';

import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import 'package:anx_reader/dao/shelf_folders.dart';
import 'package:anx_reader/service/ai/tools/models/bookshelf_organize_plan.dart';
import 'package:anx_reader/utils/color/rgb.dart';

typedef _Row = Map<String, dynamic>;
typedef _Edit = Future<void> Function(Transaction tx, ShelfFolders folders);
String _hash(Object data) =>
    sha256.convert(utf8.encode(jsonEncode(data))).toString();
const _tagRows = '(ABS(font_size-1)<0.0001 OR ABS(font_size-2)<0.0001)';
const _stale = ShelfConflict('书架内容已改变，请重新生成并确认计划。');

class ShelfConflict implements Exception {
  const ShelfConflict(this.message);
  final String message;
  @override
  String toString() => message;
}

class ShelfCommand {
  ShelfCommand._(
    this.id,
    this.before,
    this.after,
    this.description,
    this._edit,
  );
  final String id, before, after, description;
  final _Edit _edit;
}

class _Snapshot {
  _Snapshot(this.generation, this.groups, this.books, this.tags);
  final int generation;
  final Map<int, _Row> groups, books, tags;
  String get stamp => _hash([
    generation,
    groups.values.toList(),
    books.values.toList(),
    tags.values.toList(),
  ]);
  String get outcome => _hash([
    for (final g in groups.values)
      [g['id'], g['name'], g['parent_id'], g['is_deleted']],
    books.values.toList(),
    tags.values.toList(),
  ]);
  String path(int? id) {
    final parts = <String>[];
    final seen = <int>{};
    while (id != null && id > 0 && seen.add(id)) {
      final group = groups[id];
      if (group == null) break;
      parts.add(group['name'] as String);
      id = group['parent_id'];
    }
    return parts.isEmpty ? '根目录' : parts.reversed.join(' / ');
  }

  Map<int, Set<String>> links() {
    final result = <int, Set<String>>{};
    for (final row in tags.values) {
      if (row['font_size'] != 2) continue;
      final id = (row['line_height'] as num).toInt();
      final tag = tags[(row['letter_spacing'] as num).toInt()];
      if (tag != null) {
        (result[id] ??= <String>{}).add(
          "${tag['font_family']} #${tag['id']} (${rgbString(tag['line_height'])})",
        );
      }
    }
    return result;
  }

  String changes(_Snapshot next) {
    final lines = <String>[];
    for (final id in {...groups.keys, ...next.groups.keys}) {
      if (path(id) != next.path(id) ||
          !groups.containsKey(id) ||
          !next.groups.containsKey(id)) {
        lines.add(
          '文件夹 #$id  ${groups.containsKey(id) ? path(id) : "新建"} → ${next.groups.containsKey(id) ? next.path(id) : "移除"}',
        );
      }
    }
    for (final id in {...tags.keys, ...next.tags.keys}) {
      final a = tags[id], b = next.tags[id];
      if ((a ?? b)?['font_size'] != 1 || jsonEncode(a) == jsonEncode(b)) {
        continue;
      }
      String label(_Row t) =>
          "${t['font_family']} ${rgbString(t['line_height'])}";
      lines.add(
        '标签 #$id  ${a == null ? "新建" : label(a)} → ${b == null ? "移除" : label(b)}',
      );
    }
    final oldLinks = links(), newLinks = next.links();
    for (final b in books.values) {
      final id = b['id'];
      final old = path(b['group_id']),
          now = next.path(next.books[id]?['group_id']);
      final a = oldLinks[id] ?? <String>{}, z = newLinks[id] ?? <String>{};
      final oldId = b['group_id'], newId = next.books[id]?['group_id'];
      final diff = [
        if (old != now || oldId != newId) '$old #$oldId → $now #$newId',
        for (final t in z.difference(a)) '+$t',
        for (final t in a.difference(z)) '−$t',
      ];
      if (diff.isNotEmpty) {
        lines.add("《${b['title']}》 #$id  ${diff.join('  ')}");
      }
    }
    return lines.join('\n');
  }

  List<Map> inverse(_Snapshot next) {
    final undo = <Map>[];
    void delta(String table, Map<int, _Row> a, Map<int, _Row> b) {
      for (final id in {...a.keys, ...b.keys}) {
        if (jsonEncode(a[id]) == jsonEncode(b[id])) continue;
        undo.add({
          'table': table,
          'id': id,
          'old': table == 'tb_books' ? {'group_id': a[id]!['group_id']} : a[id],
        });
      }
    }

    delta('tb_groups', groups, next.groups);
    delta('tb_styles', tags, next.tags);
    delta('tb_books', books, next.books);
    return undo;
  }
}

/// Preview runs the same DAO operations under a rolled-back SQLite savepoint.
/// The durable receipt, inverse write set and the actual edit commit together.
class ShelfCommands {
  ShelfCommands(this.store);
  static final device = ShelfCommands(ShelfFolders(() => bookDao.database));
  final ShelfFolders store;
  static Future<void> _ensure(Transaction tx) async {
    await tx.execute(
      'CREATE TABLE IF NOT EXISTS shelf_revision(n INTEGER NOT NULL)',
    );
    await tx.execute(
      'INSERT INTO shelf_revision SELECT 0 WHERE NOT EXISTS(SELECT 1 FROM shelf_revision)',
    );
    await tx.execute(
      'CREATE TABLE IF NOT EXISTS shelf_receipts(id TEXT PRIMARY KEY, before_hash TEXT, after_hash TEXT, inverse TEXT, undone INTEGER NOT NULL DEFAULT 0)',
    );
    for (final t in ['tb_books', 'tb_groups', 'tb_styles']) {
      if ((await tx.rawQuery(
        "SELECT 1 FROM sqlite_master WHERE name=? AND type='table'",
        [t],
      )).isEmpty) {
        continue;
      }
      for (final op in ['INSERT', 'UPDATE', 'DELETE']) {
        final condition = op == 'UPDATE' && t == 'tb_books'
            ? 'WHEN OLD.group_id IS NOT NEW.group_id OR OLD.is_deleted IS NOT NEW.is_deleted OR OLD.title IS NOT NEW.title OR OLD.file_path IS NOT NEW.file_path'
            : '';
        await tx.execute(
          'CREATE TRIGGER IF NOT EXISTS rev_${t}_$op AFTER $op ON $t $condition BEGIN UPDATE shelf_revision SET n=n+1; END',
        );
      }
    }
  }

  static Future<_Snapshot> _read(Transaction tx) async {
    Map<int, _Row> byId(List<_Row> rows) => {
      for (final r in rows) r['id'] as int: r,
    };
    final styles = (await tx.rawQuery(
      "SELECT 1 FROM sqlite_master WHERE name='tb_styles' AND type='table'",
    )).isNotEmpty;
    return _Snapshot(
      (await tx.query('shelf_revision')).single['n'] as int,
      byId(await tx.query('tb_groups', orderBy: 'id')),
      byId(
        await tx.query(
          'tb_books',
          columns: ['id', 'title', 'file_path', 'group_id', 'is_deleted'],
          orderBy: 'id',
        ),
      ),
      styles
          ? byId(await tx.query('tb_styles', where: _tagRows, orderBy: 'id'))
          : {},
    );
  }

  Future<String> revision() => store.withTransaction((tx, _) async {
    await _ensure(tx);
    return (await _read(tx)).stamp;
  });
  Future<String?> status(String id) => store.withTransaction((tx, _) async {
    await _ensure(tx);
    final rows = await tx.query(
      'shelf_receipts',
      columns: ['undone'],
      where: 'id=?',
      whereArgs: [id],
    );
    return rows.isEmpty
        ? null
        : rows.single['undone'] == 0
        ? 'applied'
        : 'undone';
  });
  Future<bool> applied(String id) => store.withTransaction((tx, _) async {
    await _ensure(tx);
    return (await tx.query(
      'shelf_receipts',
      where: 'id=? AND undone=0',
      whereArgs: [id],
    )).isNotEmpty;
  });

  Future<ShelfCommand> _preview(
    _Edit edit,
    String? id,
    String? expected,
    String label,
  ) => store.withTransaction((tx, folders) async {
    await _ensure(tx);
    final before = await _read(tx);
    if (expected != null && expected != before.stamp) throw _stale;
    await tx.execute('SAVEPOINT shelf_preview');
    try {
      await edit(tx, folders);
      final after = await _read(tx);
      final diff = before.changes(after);
      if (diff.isEmpty) throw const ShelfConflict('没有需要修改的内容。');
      return ShelfCommand._(
        id ?? const Uuid().v4(),
        before.stamp,
        after.outcome,
        '$label\n$diff',
        edit,
      );
    } finally {
      await tx.execute('ROLLBACK TO shelf_preview');
      await tx.execute('RELEASE shelf_preview');
    }
  });

  Future<bool> _committed(Future<bool> transaction) async {
    final changed = await transaction;
    if (changed) VaultSession.device.schedule(localOnly: true);
    return changed;
  }

  Future<bool> apply(ShelfCommand command) =>
      _committed(store.withTransaction((tx, folders) async {
        final receipt = await tx.query(
          'shelf_receipts',
          where: 'id=?',
          whereArgs: [command.id],
        );
        if (receipt.isNotEmpty) {
          if (receipt.single['before_hash'] !=
              _hash([command.before, command.after])) {
            throw _stale;
          }
          return false;
        }
        final before = await _read(tx);
        if (before.stamp != command.before) throw _stale;
        await command._edit(tx, folders);
        final after = await _read(tx);
        if (after.outcome != command.after) throw _stale;
        await tx.insert('shelf_receipts', {
          'id': command.id,
          'before_hash': _hash([command.before, command.after]),
          'after_hash': after.stamp,
          'inverse': jsonEncode(before.inverse(after)),
        });
        return true;
      }));

  Future<bool> undo(String id) => _committed(store.withTransaction((tx, _) async {
    await _ensure(tx);
    final rows = await tx.query(
      'shelf_receipts',
      where: 'id=? AND undone=0',
      whereArgs: [id],
    );
    if (rows.isEmpty) return false;
    if ((await _read(tx)).stamp != rows.single['after_hash']) throw _stale;
    await tx.execute('PRAGMA defer_foreign_keys=ON');
    for (final row in jsonDecode(rows.single['inverse'] as String)) {
      final table = row['table'] as String;
      if (!const {'tb_books', 'tb_groups', 'tb_styles'}.contains(table)) {
        throw _stale;
      }
      final old = row['old'] as Map?;
      final args = [row['id']];
      if (old == null) {
        if (table == 'tb_books' ||
            await tx.delete(table, where: 'id=?', whereArgs: args) != 1) {
          throw _stale;
        }
      } else {
        final values = Map<String, Object?>.from(old);
        if (await tx.update(table, values, where: 'id=?', whereArgs: args) ==
            0) {
          if (table == 'tb_books') throw _stale;
          await tx.insert(table, values);
        }
      }
    }
    await tx.update(
      'shelf_receipts',
      {'undone': 1},
      where: 'id=?',
      whereArgs: [id],
    );
    return true;
  }));

  Future<ShelfCommand> organize(
    BookshelfOrganizePlan plan, {
    String? id,
    String? expected,
  }) => _preview(
    (tx, folders) async {
      final state = await _read(tx);
      final seen = <int>{};
      for (final b in [
        ...plan.groups.expand((g) => g.books),
        ...plan.ungroupedBooks,
      ]) {
        final row = state.books[b.bookId];
        if (!seen.add(b.bookId) ||
            row == null ||
            row['is_deleted'] != 0 ||
            row['title'] != b.title ||
            (b.previousGroupId != null &&
                (row['group_id'] ?? 0) != b.previousGroupId)) {
          throw _stale;
        }
      }
      for (final group in plan.groups) {
        final ids = group.books.map((b) => b.bookId);
        final name = group.proposedName?.trim();
        if (group.createNew) {
          await folders.create(
            0,
            name == null || name.isEmpty ? 'New group' : name,
            books: ids,
          );
        } else {
          if (group.currentName != null &&
              group.currentName != state.groups[group.groupId]?['name']) {
            throw _stale;
          }
          if (group.willRename && name != null && name.isNotEmpty) {
            await folders.rename(group.groupId, name);
          }
          await folders.moveBooks(ids, group.groupId);
        }
      }
      await folders.moveBooks(plan.ungroupedBooks.map((b) => b.bookId), 0);
      for (final id in plan.cleanupGroupIds) {
        await folders.removeIfEmpty(id);
      }
    },
    id,
    expected,
    '整理文件夹',
  );

  Future<ShelfCommand> tagPlan(
    Map<String, dynamic> input, {
    String? id,
    String? expected,
    bool replace = false,
  }) {
    final plan = jsonDecode(jsonEncode(input)) as _Row;
    final merges = plan['mergeTags'] as List? ?? [];
    return _preview(
      (tx, _) async {
        final rows = await _read(tx);
        final tags = {
          for (final t in rows.tags.values)
            if (t['font_size'] == 1) t['id'] as int: t['font_family'] as String,
        };
        int? byName(String name) => tags.keys
            .where((k) => tags[k]!.toLowerCase() == name.toLowerCase())
            .firstOrNull;
        Future<int> ensure(Map spec) async {
          final name = (spec['name'] as String).trim();
          if (name.isEmpty) throw _stale;
          final found = byName(name);
          if (found != null) return found;
          final id = await tx.insert('tb_styles', {
            'font_size': 1.0,
            'font_family': name,
            'line_height': (parseRgb(spec['rgb']) ?? 0).toDouble(),
          });
          tags[id] = name;
          return id;
        }

        final links = <int, Set<int>>{};
        for (final row in rows.tags.values.where((r) => r['font_size'] == 2)) {
          (links[(row['line_height'] as num).toInt()] ??= <int>{}).add(
            (row['letter_spacing'] as num).toInt(),
          );
        }
        final affected = <int>{};
        for (final m in merges) {
          final int from = m['sourceId'], to = m['targetId'];
          if (from == to || !tags.containsKey(from) || !tags.containsKey(to)) {
            throw _stale;
          }
          for (final pair in links.entries) {
            if (pair.value.remove(from)) {
              pair.value.add(to);
              affected.add(pair.key);
            }
          }
          tags.remove(from);
          await tx.delete(
            'tb_styles',
            where: 'id=? AND font_size=1',
            whereArgs: [from],
          );
        }
        for (final spec in plan['updateTags'] ?? []) {
          final int id = spec['id'];
          if (!tags.containsKey(id)) throw _stale;
          final name = (spec['name'] as String? ?? tags[id]!).trim();
          if (name.isEmpty || (byName(name) ?? id) != id) throw _stale;
          tags[id] = name;
          await tx.update(
            'tb_styles',
            {
              'font_family': name,
              if (spec['rgb'] != null)
                'line_height': parseRgb(spec['rgb'])?.toDouble(),
            },
            where: 'id=?',
            whereArgs: [id],
          );
        }
        for (final tag in plan['createTags'] ?? []) {
          await ensure(tag);
        }
        for (final book in plan['books'] ?? []) {
          final int id = book['bookId'];
          final b = rows.books[id];
          if (b == null ||
              b['is_deleted'] != 0 ||
              b['title'] != book['bookTitle']) {
            throw _stale;
          }
          final desired = links[id] ??= <int>{};
          if (replace) desired.clear();
          for (final tag in book['finalTags']) {
            desired.add(await ensure(tag));
          }
          affected.add(id);
        }
        for (final id in affected) {
          if (rows.books[id] == null) throw _stale;
          final desired = Set.of(links[id]!);
          for (final old in rows.tags.values.where(
            (r) => r['font_size'] == 2 && r['line_height'] == id,
          )) {
            if (!desired.remove((old['letter_spacing'] as num).toInt())) {
              await tx.delete(
                'tb_styles',
                where: 'id=?',
                whereArgs: [old['id']],
              );
            }
          }
          for (final tag in desired) {
            await tx.insert('tb_styles', {
              'font_size': 2.0,
              'line_height': id.toDouble(),
              'letter_spacing': tag.toDouble(),
            });
          }
        }
      },
      id,
      expected,
      [
        replace ? '替换所列书籍的标签' : '追加标签，保留已有标签',
        for (final m in merges) "同名合并 #${m['sourceId']} → #${m['targetId']}",
      ].join('\n'),
    );
  }
}
