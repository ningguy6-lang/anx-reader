import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:anx_reader/service/ai/tools/models/bookshelf_organize_plan.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'shelf_commands.dart';

class BookshelfOrganizeService {
  BookshelfOrganizeService(this._ref);
  final Ref _ref;

  Future<void> applyPlan(BookshelfOrganizePlan plan) async {
    final store = ShelfCommands(_ref.read(shelfFoldersProvider));
    await store.apply(await store.organize(plan));
    if (!_ref.mounted) return;
    _ref.invalidate(bookListProvider);
    _ref.invalidate(groupDaoProvider);
  }
}

final bookshelfOrganizeServiceProvider = Provider<BookshelfOrganizeService>(
  (ref) => BookshelfOrganizeService(ref),
);
