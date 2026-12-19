import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/tb_group.dart';

/// Groups are independent of their books. An empty folder is still a folder.
class ShelfTree {
  ShelfTree(Iterable<TbGroup> groups, [Iterable<Book> books = const []]) {
    for (final group in groups) {
      if (group.id > 0 && group.isDeleted == 0) _folders[group.id] = group;
    }
    // Keep orphaned entries accessible. Break any malformed parent cycle at
    // one edge before constructing child lists or walking the tree.
    for (final folder in _folders.values) {
      _parents[folder.id] = resolve(folder.parentId);
    }
    final checked = <int>{0};
    for (final id in _folders.keys) {
      if (checked.contains(id)) continue;
      final path = <int>{};
      var node = id;
      while (!checked.contains(node)) {
        if (!path.add(node)) {
          _parents[node] = 0;
          break;
        }
        node = parentOf(node);
      }
      checked.addAll(path);
    }
    for (final folder in _folders.values) {
      (_children[parentOf(folder.id)] ??= []).add(folder);
    }
    for (final siblings in _children.values) {
      siblings.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
    }
    for (final book in books) {
      if (book.isDeleted) continue;
      (_books[resolve(book.groupId)] ??= []).add(book);
    }
    // Fold subtree totals bottom up, without recursively traversing deep trees.
    final order = [0];
    for (var i = 0; i < order.length; i++) {
      order.addAll(childrenOf(order[i]).map((f) => f.id));
    }
    for (final id in order.reversed) {
      _counts[id] = childrenOf(id).fold<int>(
        booksIn(id).length,
        (count, child) => count + countIn(child.id),
      );
    }
  }

  final _folders = <int, TbGroup>{};
  final _parents = <int, int>{};
  final _children = <int, List<TbGroup>>{};
  final _books = <int, List<Book>>{};
  final _counts = <int, int>{};

  Iterable<TbGroup> get folders => _folders.values;
  TbGroup? operator [](int id) => _folders[id];
  int resolve(int? id) => id != null && _folders.containsKey(id) ? id : 0;
  int parentOf(int id) => _parents[id] ?? 0;
  List<TbGroup> childrenOf(int id) => _children[id] ?? const [];
  List<Book> booksIn(int id) => _books[id] ?? const [];
  int countIn(int id) => _counts[id] ?? 0;

  /// Prefer the books visible on opening this folder, then fill any free
  /// slots from child folders in shelf order. Only visit nonempty branches.
  List<Book> previewIn(int id) {
    final preview = <Book>[];
    final pending = [id];
    for (var i = 0; i < pending.length; i++) {
      final folder = pending[i];
      preview.addAll(booksIn(folder).take(4 - preview.length));
      if (preview.length == 4) break;
      for (final child in childrenOf(folder)) {
        if (countIn(child.id) > 0) pending.add(child.id);
      }
    }
    return preview;
  }

  List<int> pathTo(int folder) {
    final path = <int>[];
    for (var id = resolve(folder); id != 0; id = parentOf(id)) {
      path.add(id);
    }
    return [0, ...path.reversed];
  }

  bool nameTaken(int parent, String name, {int? except}) {
    final key = name.trim().toLowerCase();
    return childrenOf(parent)
        .any((f) => f.id != except && f.name.trim().toLowerCase() == key);
  }
}
