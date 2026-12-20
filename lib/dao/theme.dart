import 'package:anx_reader/dao/base_dao.dart';
import 'package:anx_reader/models/read_theme.dart';

class ThemeDao extends BaseDao {
  ThemeDao();

  static const String table = 'tb_themes';

  Future<int> insertTheme(ReadTheme readTheme) {
    return database.then((db) => db.insert(table, readTheme.toMap()));
  }

  Future<List<ReadTheme>> selectThemes() async {
    final db = await database;
    return db.transaction((tx) async {
      final rows = await tx.query(table, orderBy: 'id');
      for (final id in [1, 2]) {
        if (!rows.any((item) => item['id'] == id)) {
          final defaults = ReadTheme.builtin(id);
          await tx.insert(table, {'id': id, ...defaults.toMap()});
        }
      }
      return (await tx.query(
        table,
        orderBy: 'id',
      )).map(ReadTheme.fromDb).toList();
    });
  }

  Future<void> deleteTheme(int id) async {
    if (id <= 2) throw StateError('Built-in theme');
    await (await database).transaction((tx) async {
      final n = await tx.rawDelete(
        'DELETE FROM tb_themes WHERE id=? AND (SELECT count(*) FROM tb_themes)>2',
        [id],
      );
      if (n != 1) throw StateError('Theme not removable');
    });
  }

  Future<void> updateTheme(ReadTheme theme) async {
    if (await (await database).update(
          table,
          theme.toMap(),
          where: 'id=?',
          whereArgs: [theme.id],
        ) !=
        1) {
      throw StateError('Theme changed');
    }
  }

  Future<ReadTheme> selectReadThemeById(int id) async {
    final theme = await querySingle(
      table,
      mapper: ReadTheme.fromDb,
      where: 'id = ?',
      whereArgs: [id],
    );

    if (theme == null) {
      throw StateError('Theme with id $id not found');
    }
    return theme;
  }
}

final themeDao = ThemeDao();
