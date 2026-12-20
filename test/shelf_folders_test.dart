import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/dao/shelf_folders.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/shelf_tree.dart';
import 'package:anx_reader/models/tb_group.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:anx_reader/service/ai/tools/models/bookshelf_organize_plan.dart';
import 'package:anx_reader/service/ai/tools/models/bookshelf_organize_plan_group.dart';
import 'package:anx_reader/service/ai/tools/models/bookshelf_organize_plan_book.dart';
import 'package:anx_reader/service/bookshelf/bookshelf_organize_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _MemoryBookDao extends BookDao {
  _MemoryBookDao(this.db);
  final Database db;

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    ConflictAlgorithm? conflictAlgorithm,
  }) => db.insert(table, values, conflictAlgorithm: conflictAlgorithm);

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) => db.update(
    table,
    values,
    where: where,
    whereArgs: whereArgs,
    conflictAlgorithm: conflictAlgorithm,
  );
}

Future<Database> folderTestDb() async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfiNoIsolate.openDatabase(
    inMemoryDatabasePath,
  );
  addTearDown(db.close);
  await db.execute('PRAGMA foreign_keys = ON');
  await db.execute(createGroupSQL);
  await db.execute(createBookSQL);
  await db.execute('ALTER TABLE tb_books ADD COLUMN rating REAL');
  await db.execute('ALTER TABLE tb_books ADD COLUMN group_id INTEGER');
  await db.execute('ALTER TABLE tb_books ADD COLUMN file_md5 TEXT');
  await db.insert('tb_groups', {'id': 0, 'name': 'Root'});
  for (var id = 1; id <= 3; id++) {
    final book = Book.mock().copyWith(
      id: id,
      title: 'Book $id',
      filePath: 'file/$id.epub',
      coverPath: 'cover/$id.png',
      readingPercentage: id == 1 ? 1 : 0,
      lastReadPosition: 'cfi-$id',
      isDeleted: id == 3,
    );
    await db.insert('tb_books', {'id': id, ...book.toMap()});
  }
  return db;
}

Future<List<Book>> readShelfBooks(Database db) async => [
  for (final row in await db.query('tb_books', where: 'is_deleted = 0'))
    Book.fromDb(row),
];

void main() {
  late Database db;
  late ShelfFolders dao;
  test(
    'metadata editing preserves remote progress and rejects a stale title',
    () async {
      final old = (await readShelfBooks(db)).first;
      final dao = _MemoryBookDao(db);
      await db.update(
        'tb_books',
        {'reading_percentage': 0.36, 'last_read_position': 'remote'},
        where: 'id=?',
        whereArgs: [old.id],
      );
      await dao.editDetails(old, title: 'New title', author: 'New author');
      await expectLater(dao.editDetails(old, title: 'stale'), throwsStateError);
      await dao.editDetails(old, rating: 4);
      final saved = (await readShelfBooks(db)).first;
      expect(saved.title, 'New title');
      expect(saved.rating, 4);
      expect(saved.readingPercentage, 0.36);
      expect(saved.lastReadPosition, 'remote');
    },
  );
  setUp(() async {
    db = await folderTestDb();
    dao = ShelfFolders(() async => db);
  });

  test(
    'insert in a subfolder and save progress from a stale reader after a move',
    () async {
      final books = _MemoryBookDao(db);
      final id = await dao.create(await dao.create(0, 'A'), 'B');
      final imported = Book.mock().copyWith(id: -1, groupId: id);
      imported.id = await books.insertBook(imported);
      expect((await readShelfBooks(db)).last.groupId, id);
      await dao.moveBooks([imported.id], 0);
      await books.updateBook(imported.copyWith(lastReadPosition: 'page-90'));
      final saved = (await readShelfBooks(db)).last;
      expect(saved.groupId, 0);
      expect(saved.lastReadPosition, 'page-90');
    },
  );

  test(
    'organizer cannot reuse a live folder ID or clear a folder with children',
    () async {
      final parent = await dao.create(0, 'History');
      final child = await dao.create(parent, 'China', books: [2]);
      final container = ProviderContainer.test(
        overrides: [shelfFoldersProvider.overrideWithValue(dao)],
      );
      final service = container.read(bookshelfOrganizeServiceProvider);
      await service.applyPlan(
        BookshelfOrganizePlan(
          groups: [
            BookshelfOrganizePlanGroup(
              groupId: parent,
              createNew: true,
              proposedName: 'Poetry',
              books: const [
                BookshelfOrganizePlanBook(bookId: 1, title: 'Book 1'),
              ],
            ),
          ],
          cleanupGroupIds: [parent],
        ),
      );
      final tree = ShelfTree(await dao.all(), await readShelfBooks(db));
      expect(tree[parent]!.name, 'History');
      expect(tree.parentOf(child), parent);
      expect(tree.booksIn(child).single.id, 2);
      expect(
        tree
            .booksIn(tree.folders.singleWhere((f) => f.name == 'Poetry').id)
            .single
            .id,
        1,
      );
      await expectLater(
        dao.batch((batch) async {
          await batch.rename(child, 'Changed');
          await batch.moveBooks([999], 0);
        }),
        throwsA(FolderIssue.missing),
      );
      expect(ShelfTree(await dao.all())[child]!.name, 'China');
    },
  );

  test('empty and single-book folders persist across reloads, totals include descendants', () async {
    final parent = await dao.create(0, 'History');
    final child = await dao.create(parent, '  China  ', books: [1]);
    final empty = await dao.create(child, 'Qin');
    final tree = ShelfTree(
      await ShelfFolders(() async => db).all(),
      await readShelfBooks(db),
    );
    expect(tree.childrenOf(0).single.id, parent);
    expect(tree.childrenOf(parent).single.name, 'China');
    expect(tree.childrenOf(child).single.id, empty);
    expect(tree.booksIn(0).single.id, 2);
    expect(tree.booksIn(parent), isEmpty);
    expect(tree.booksIn(child).single.id, 1);
    expect(tree.pathTo(empty), [0, parent, child, empty]);
    expect(
      [
        tree.countIn(0),
        tree.countIn(parent),
        tree.countIn(child),
        tree.countIn(empty),
      ],
      [2, 1, 1, 0],
    );
  });

  test('whole-folder moves and dissolving a level preserve children and file metadata', () async {
    final before = await db.query('tb_books');
    final a = await dao.create(0, 'A', books: [1]);
    final b = await dao.create(a, 'B', books: [2]);
    final c = await dao.create(0, 'C');
    await dao.rename(b, 'D');
    await dao.move(a, c);
    await dao.dissolve(a);
    final tree = ShelfTree(await dao.all(), await readShelfBooks(db));
    expect(tree[a], isNull);
    expect(tree.pathTo(b), [0, c, b]);
    expect(tree[b]?.name, 'D');
    expect(tree.booksIn(c).single.id, 1);
    expect(tree.booksIn(b).single.id, 2);
    await dao.moveBooks([1, 2], 0);
    final after = await db.query('tb_books');
    expect(after, before);
  });

  test(
    'invalid moves, stale requests and name collisions are atomic',
    () async {
      final a = await dao.create(0, 'A');
      final b = await dao.create(a, 'B');
      await dao.create(0, 'B');
      await expectLater(dao.move(a, b), throwsA(FolderIssue.cycle));
      await expectLater(dao.move(a, a), throwsA(FolderIssue.cycle));
      await expectLater(dao.move(0, b), throwsA(FolderIssue.missing));
      await expectLater(dao.create(a, ' b '), throwsA(FolderIssue.duplicate));
      await expectLater(dao.create(a, '  '), throwsA(FolderIssue.invalidName));
      await expectLater(dao.move(b, 0), throwsA(FolderIssue.duplicate));
      await expectLater(dao.dissolve(a), throwsA(FolderIssue.duplicate));
      await expectLater(dao.dissolve(0), throwsA(FolderIssue.missing));
      await expectLater(dao.moveBooks([1], 99), throwsA(FolderIssue.missing));
      await expectLater(dao.moveBooks([1, 3], b), throwsA(FolderIssue.missing));
      await expectLater(
        dao.create(a, 'C', books: [2, 99]),
        throwsA(FolderIssue.missing),
      );
      final tree = ShelfTree(await dao.all(), await readShelfBooks(db));
      expect(tree.folders.length, 3);
      expect(tree.pathTo(b), [0, a, b]);
      expect(tree.booksIn(0).map((b) => b.id), [1, 2]);
    },
  );

  test(
    'folder preview prefers direct books, then nearby children in shelf order',
    () {
      final tree = ShelfTree(
        const [
          TbGroup(id: 1, name: 'Parent'),
          TbGroup(id: 2, name: 'B', parentId: 1),
          TbGroup(id: 3, name: 'A', parentId: 1),
          TbGroup(id: 4, name: 'Nested', parentId: 3),
          TbGroup(id: 5, name: 'Empty'),
        ],
        [
          Book.mock().copyWith(id: 1, groupId: 4),
          Book.mock().copyWith(id: 2, groupId: 2),
          Book.mock().copyWith(id: 3, groupId: 1, isDeleted: true),
          Book.mock().copyWith(id: 4, groupId: 3),
          Book.mock().copyWith(id: 9, groupId: 1),
          Book.mock().copyWith(id: 5, groupId: 1),
          Book.mock().copyWith(id: 6),
        ],
      );
      expect(tree.previewIn(1).map((b) => b.id), [9, 5, 4, 2]);
      expect(tree.countIn(1), 5);
      expect(tree.previewIn(3).map((b) => b.id), [4, 1]);
      expect(tree.previewIn(5), isEmpty);
    },
  );

  test(
    'deep, orphaned or cyclic data is still reachable without recursion',
    () {
      final tree = ShelfTree(
        [
          for (var id = 1; id <= 1000; id++)
            TbGroup(id: id, name: '$id', parentId: id - 1),
          const TbGroup(id: 1100, name: 'Broken', parentId: 1101),
          const TbGroup(id: 1101, name: 'Parent', parentId: 1100),
          const TbGroup(id: 1102, name: 'Orphaned', parentId: 1200),
        ],
        [
          Book.mock().copyWith(groupId: 1000),
          Book.mock().copyWith(id: 2, groupId: 1100),
          Book.mock().copyWith(id: 3, groupId: 1200),
        ],
      );
      expect(tree.countIn(0), 3);
      expect(tree.previewIn(1).single.id, 1);
      expect(tree.booksIn(0).single.id, 3);
      expect(tree.pathTo(1000).length, 1001);
      expect(tree.pathTo(1101).first, 0);
      expect(tree.pathTo(1102), [0, 1102]);
    },
  );
}
