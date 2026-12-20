import 'package:anx_reader/models/shelf_tree.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/models/tb_group.dart';
import 'package:sqflite/sqflite.dart';

enum FolderIssue implements Exception { missing, duplicate, invalidName, cycle }

/// Folder operations only change local membership, never the book files or
/// reading timestamps. Recheck the destination inside each write transaction.
class ShelfFolders {
  ShelfFolders(this._open) : _transaction = null;
  ShelfFolders._batch(this._open, this._transaction);

  final Future<Database> Function() _open;
  final Transaction? _transaction;

  Future<T> withTransaction<T>(
    Future<T> Function(Transaction, ShelfFolders) callback,
  ) async {
    final current = _transaction;
    if (current != null) return callback(current, this);
    return (await _open()).transaction(
      (tx) => callback(tx, ShelfFolders._batch(_open, tx)),
    );
  }

  /// Use the same transaction for every step of an accepted organization plan.
  Future<void> batch(Future<void> Function(ShelfFolders) write) async {
    if (_transaction != null) return write(this);
    final db = await _open();
    await db.transaction((tx) => write(ShelfFolders._batch(_open, tx)));
    VaultSession.device.schedule(localOnly: true);
  }

  Future<List<TbGroup>> all([DatabaseExecutor? executor]) async {
    final db = executor ?? _transaction ?? await _open();
    final rows = await db.query('tb_groups', where: 'is_deleted = 0');
    return [
      for (final row in rows)
        TbGroup(
          id: row['id'] as int,
          name: row['name'] as String? ?? '',
          parentId: row['parent_id'] as int?,
          createTime: row['create_time'] as String?,
          updateTime: row['update_time'] as String?,
        ),
    ];
  }

  Future<T> _edit<T>(
    Future<T> Function(Transaction, ShelfTree) operation,
  ) async {
    final tx = _transaction;
    if (tx != null) return operation(tx, ShelfTree(await all(tx)));
    final db = await _open();
    final result = await db.transaction(
      (tx) async => operation(tx, ShelfTree(await all(tx))),
    );
    VaultSession.device.schedule(localOnly: true);
    return result;
  }

  Future<void> removeIfEmpty(int id) async {
    if (id <= 0) return;
    final db = _transaction ?? await _open();
    await db.delete(
      'tb_groups',
      where:
          'id = ? AND NOT EXISTS (SELECT 1 FROM tb_groups WHERE parent_id = ?) '
          'AND NOT EXISTS (SELECT 1 FROM tb_books WHERE group_id = ?)',
      whereArgs: [id, id, id],
    );
  }

  void _requireFolder(ShelfTree tree, int id) {
    if (id != 0 && tree[id] == null) throw FolderIssue.missing;
  }

  String _name(ShelfTree tree, int parent, String input, {int? except}) {
    final name = input.trim();
    if (name.isEmpty) throw FolderIssue.invalidName;
    if (tree.nameTaken(parent, name, except: except)) {
      throw FolderIssue.duplicate;
    }
    return name;
  }

  Future<int> create(
    int parent,
    String name, {
    Iterable<int> books = const [],
  }) => _edit((tx, tree) async {
    _requireFolder(tree, parent);
    final now = DateTime.now().toIso8601String();
    final id = await tx.insert('tb_groups', {
      'name': _name(tree, parent, name),
      'parent_id': parent,
      'create_time': now,
      'update_time': now,
    });
    await _assign(tx, books, id);
    return id;
  });

  Future<void> rename(int id, String name) => _edit((tx, tree) async {
    if (tree[id] == null) throw FolderIssue.missing;
    await tx.update(
      'tb_groups',
      {
        'name': _name(tree, tree.parentOf(id), name, except: id),
        'update_time': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  });

  Future<void> move(int id, int parent) => _edit((tx, tree) async {
    final folder = tree[id];
    if (folder == null) throw FolderIssue.missing;
    _requireFolder(tree, parent);
    if (tree.pathTo(parent).contains(id)) throw FolderIssue.cycle;
    _name(tree, parent, folder.name, except: id);
    await tx.update(
      'tb_groups',
      {'parent_id': parent, 'update_time': DateTime.now().toIso8601String()},
      where: 'id = ?',
      whereArgs: [id],
    );
  });

  Future<void> moveBooks(Iterable<int> ids, int parent) =>
      _edit((tx, tree) async {
        _requireFolder(tree, parent);
        await _assign(tx, ids, parent);
      });

  Future<void> _assign(
    Transaction tx,
    Iterable<int> bookIds,
    int parent,
  ) async {
    final ids = bookIds.toSet();
    if (ids.isEmpty) return;
    final batch = tx.batch();
    for (final id in ids) {
      batch.update(
        'tb_books',
        {'group_id': parent},
        where: 'id = ? AND is_deleted = 0',
        whereArgs: [id],
      );
    }
    final results = await batch.commit();
    if (results.any((count) => count != 1)) throw FolderIssue.missing;
  }

  Future<void> dissolve(int id) => _edit((tx, tree) async {
    if (tree[id] == null) throw FolderIssue.missing;
    final parent = tree.parentOf(id);
    for (final child in tree.childrenOf(id)) {
      _name(tree, parent, child.name, except: id);
    }
    await tx.update(
      'tb_books',
      {'group_id': parent},
      where: 'group_id = ?',
      whereArgs: [id],
    );
    await tx.update(
      'tb_groups',
      {'parent_id': parent, 'update_time': DateTime.now().toIso8601String()},
      where: 'parent_id = ?',
      whereArgs: [id],
    );
    await tx.delete('tb_groups', where: 'id = ?', whereArgs: [id]);
  });
}
