import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:anx_reader/service/ai/tools/models/bookshelf_organize_plan.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class BookshelfOrganizeService {
  BookshelfOrganizeService(this._ref);

  final Ref _ref;

  Future<void> applyPlan(BookshelfOrganizePlan plan) async {
    final folders = _ref.read(shelfFoldersProvider);
    await folders.batch((store) async {
      for (final group in plan.groups) {
        final ids = group.books.map((book) => book.bookId);
        final name = group.proposedName?.trim();
        if (group.createNew) {
          // A proposed ID is local to the plan. SQLite allocates the folder ID.
          await store.create(
            0,
            name == null || name.isEmpty ? 'New group' : name,
            books: ids,
          );
        } else {
          if (name != null && name.isNotEmpty && group.willRename) {
            await store.rename(group.groupId, name);
          }
          await store.moveBooks(ids, group.groupId);
        }
      }
      if (plan.ungroupedBooks.isNotEmpty) {
        await store.moveBooks(
          plan.ungroupedBooks.map((book) => book.bookId),
          0,
        );
      }
      for (final id in plan.cleanupGroupIds) {
        await store.removeIfEmpty(id);
      }
    });
    if (!_ref.mounted) return;
    _ref.invalidate(bookListProvider);
    _ref.invalidate(groupDaoProvider);
  }
}

final bookshelfOrganizeServiceProvider = Provider<BookshelfOrganizeService>(
  (ref) => BookshelfOrganizeService(ref),
);
