import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/dao/shelf_folders.dart';
import 'package:anx_reader/service/bookshelf/shelf_commands.dart';
import 'package:anx_reader/service/ai/tools/models/bookshelf_organize_plan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'shelf_folders_test.dart' show folderTestDb;

void main() {
  late Database db;
  late ShelfFolders folders;
  late ShelfCommands commands;
  setUp(() async {
    db = await folderTestDb();
    await db.execute(createStyleSQL);
    folders = ShelfFolders(() => Future.value(db));
    commands = ShelfCommands(folders);
    for (final (i, name) in ['旧', '新'].indexed) {
      await db.insert('tb_styles', {
        'id': i + 1,
        'font_size': 1.0,
        'font_family': name,
      });
    }
    for (final id in [1, 2]) {
      await db.insert('tb_styles', {
        'font_size': 2.0,
        'line_height': id.toDouble(),
        'letter_spacing': 1.0,
      });
    }
  });
  final plan = BookshelfOrganizePlan.fromJson({
    'groups': [
      {
        'groupId': 9,
        'createNew': true,
        'proposedName': 'History',
        'books': [
          {'bookId': 1, 'title': 'Book 1', 'previousGroupId': 0},
        ],
      },
    ],
  });
  final tags = {
    'books': [
      {
        'bookId': 1,
        'bookTitle': 'Book 1',
        'finalTags': [
          {'name': '新'},
        ],
      },
    ],
  };
  Future<List<int>> links(int id) async => [
    for (final r in await db.query(
      'tb_styles',
      where: 'font_size=2 AND line_height=?',
      whereArgs: [id],
      orderBy: 'id',
    ))
      (r['letter_spacing'] as num).toInt(),
  ];
  test('savepoint preview, duplicate delivery and persisted rollback leave progress intact', () async {
    final command = await commands.organize(plan, id: 'A');
    expect(command.description, contains('History'));
    expect((await db.query('tb_groups')), hasLength(1));
    expect(await commands.apply(command), true);
    expect(await commands.apply(command), false);
    expect(await db.query('tb_groups'), hasLength(2));
    await db.update('tb_books', {'last_read_position': 'later'}, where: 'id=1');
    expect(await ShelfCommands(folders).undo('A'), true);
    expect(await commands.undo('A'), false);
    expect(await commands.apply(command), false);
    final row = (await db.query('tb_books', where: 'id=1')).single;
    expect(row['last_read_position'], 'later');
    expect(row['group_id'], 0);
    expect(await db.query('tb_groups'), hasLength(1));
  });
  test(
    'stale generation and ABA are rejected before confirmation and on apply',
    () async {
      final revision = await commands.revision();
      final command = await commands.organize(plan);
      final folder = await folders.create(0, 'A');
      await folders.moveBooks([1], folder);
      await folders.moveBooks([1], 0);
      await folders.dissolve(folder);
      await expectLater(commands.apply(command), throwsA(isA<ShelfConflict>()));
      await expectLater(
        commands.organize(plan, expected: revision),
        throwsA(isA<ShelfConflict>()),
      );
      expect(await commands.applied(command.id), isFalse);
    },
  );
  test('reuse of an ID for a different preview is rejected', () async {
    final a = await commands.tagPlan(tags, id: 'same');
    final b = await commands.tagPlan(tags, id: 'same', replace: true);
    await commands.apply(a);
    await expectLater(commands.apply(b), throwsA(isA<ShelfConflict>()));
    expect(await links(1), [1, 2]);
  });
  test(
    'append by default, explicit replacement shows removals and can be undone',
    () async {
      final first = await commands.tagPlan(tags);
      expect(first.description, contains('+新'));
      expect(first.description, isNot(contains('−旧')));
      expect(await links(1), [1]);
      await commands.apply(first);
      expect(await links(1), [1, 2]);
      final replace = await commands.tagPlan(tags, replace: true);
      expect(replace.description, contains('−旧'));
      await commands.apply(replace);
      expect(await links(1), [2]);
      expect(await links(2), [1]);
      await commands.undo(replace.id);
      expect(await links(1), [1, 2]);
    },
  );
  test('same-name merge discloses both books and rejects stale undo', () async {
    await db.update('tb_styles', {'font_family': '同名'}, where: 'font_size=1');
    final before = await db.query('tb_styles');
    final cmd = await commands.tagPlan({
      'mergeTags': [
        {'sourceId': 1, 'targetId': 2},
      ],
    });
    expect(cmd.description, contains('Book 1'));
    expect(cmd.description, contains('Book 2'));
    expect(cmd.description, contains('同名合并'));
    expect(cmd.description, contains('+同名 #2'));
    expect(cmd.description, contains('−同名 #1'));
    await commands.apply(cmd);
    expect(await links(2), [2]);
    await commands.undo(cmd.id);
    expect(await db.query('tb_styles'), before);
    await db.update('tb_styles', {'font_family': '新'}, where: 'id=2');
    final next = await commands.tagPlan(tags);
    await commands.apply(next);
    await db.update('tb_styles', {'font_family': 'modified'}, where: 'id=1');
    await expectLater(commands.undo(next.id), throwsA(isA<ShelfConflict>()));
  });
  test(
    'a failed batch rolls back the receipt, links and created tag',
    () async {
      final before = await db.query('tb_styles');
      final command = await commands.tagPlan({
        'books': [
          {
            'bookId': 1,
            'bookTitle': 'Book 1',
            'finalTags': [
              {'name': 'New'},
            ],
          },
        ],
      });
      await db.execute(
        "CREATE TRIGGER fail BEFORE INSERT ON tb_styles WHEN NEW.font_size=2 BEGIN SELECT RAISE(ABORT,'disk'); END",
      );
      await expectLater(
        commands.apply(command),
        throwsA(isA<DatabaseException>()),
      );
      expect(await db.query('tb_styles'), before);
      expect(await commands.status(command.id), isNull);
    },
  );
}
