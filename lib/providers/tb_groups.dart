import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/dao/shelf_folders.dart';
import 'package:anx_reader/models/tb_group.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'tb_groups.g.dart';

final shelfFoldersProvider = Provider(
  (ref) => ShelfFolders(() => DBHelper().database),
);

@riverpod
class GroupDao extends _$GroupDao {
  @override
  Future<List<TbGroup>> build() => ref.watch(shelfFoldersProvider).all();

  Future<void> refresh() async {
    ref.invalidateSelf();
  }
}
