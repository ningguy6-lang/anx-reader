import 'dart:math' as math;

import 'package:anx_reader/dao/shelf_folders.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/shelf_tree.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

String folderLabel(BuildContext context, ShelfTree tree, int id) =>
    tree[id]?.name ?? L10n.of(context).navBarBookshelf;

String _pathLabel(BuildContext context, ShelfTree tree, int id) => tree
    .pathTo(id)
    .map((part) => folderLabel(context, tree, part))
    .join('  ›  ');

Future<T?> editShelf<T>(
  BuildContext context,
  WidgetRef ref,
  Future<T> Function(ShelfFolders) edit,
) async {
  try {
    final result = await edit(ref.read(shelfFoldersProvider));
    if (context.mounted) {
      ref.invalidate(groupDaoProvider);
      ref.invalidate(bookListProvider);
    }
    return result;
  } catch (error) {
    if (!context.mounted) return null;
    final l = L10n.of(context);
    final message = error == FolderIssue.duplicate
        ? l.shelfDuplicate
        : l.commonFailed;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
    return null;
  }
}

Future<String?> askFolderName(
  BuildContext context,
  ShelfTree tree,
  int parent, {
  int? rename,
}) {
  final l = L10n.of(context);
  final key = GlobalKey<FormState>();
  var name = rename == null ? '' : tree[rename]!.name;
  return showDialog<String>(
    context: context,
    builder: (context) {
      void submit() {
        if (key.currentState!.validate()) Navigator.pop(context, name.trim());
      }

      return AlertDialog(
        title: Text(rename == null ? l.shelfNewFolder : l.shelfRename),
        scrollable: true,
        content: SizedBox(
          width: 340,
          child: Form(
            key: key,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _pathLabel(context, tree, parent),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 18),
                TextFormField(
                  key: const ValueKey('folder-name'),
                  initialValue: name,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.folder_outlined),
                    labelText: l.shelfFolderName,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (value) => name = value,
                  onFieldSubmitted: (_) => submit(),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return l.commonInputCannotBeEmpty;
                    }
                    return tree.nameTaken(parent, value, except: rename)
                        ? l.shelfDuplicate
                        : null;
                  },
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.commonCancel),
          ),
          FilledButton(onPressed: submit, child: Text(l.commonSave)),
        ],
      );
    },
  );
}

Future<int?> pickShelfFolder(
  BuildContext context,
  ShelfTree tree,
  int current, {
  bool moving = false,
  int? exclude,
}) => showDialog<int>(
  context: context,
  builder: (_) => _FolderPicker(
    tree: tree,
    current: tree.resolve(current),
    moving: moving,
    exclude: exclude,
  ),
);

class _FolderPicker extends ConsumerStatefulWidget {
  const _FolderPicker({
    required this.tree,
    required this.current,
    required this.moving,
    this.exclude,
  });

  final ShelfTree tree;
  final int current;
  final bool moving;
  final int? exclude;

  @override
  ConsumerState<_FolderPicker> createState() => _FolderPickerState();
}

class _FolderPickerState extends ConsumerState<_FolderPicker> {
  late int selected = widget.current;
  late final expanded = widget.tree.pathTo(selected).toSet();
  String query = '';

  List<(int, int)> _rows() {
    final tree = widget.tree;
    if (query.isNotEmpty) {
      return [
        for (final f in tree.folders)
          if (f.name.toLowerCase().contains(query) &&
              (widget.exclude == null ||
                  !tree.pathTo(f.id).contains(widget.exclude)))
            (f.id, 0),
      ];
    }
    final result = <(int, int)>[];
    final stack = [(0, 0)];
    while (stack.isNotEmpty) {
      final (id, depth) = stack.removeLast();
      if (id == widget.exclude) continue;
      result.add((id, depth));
      if (expanded.contains(id)) {
        for (final child in tree.childrenOf(id).reversed) {
          stack.add((child.id, depth + 1));
        }
      }
    }
    return result;
  }

  Future<void> _newFolder() async {
    final name = await askFolderName(context, widget.tree, selected);
    if (!mounted || name == null) return;
    final id = await editShelf(
      context,
      ref,
      (dao) => dao.create(selected, name),
    );
    if (mounted && id != null) Navigator.pop(context, id);
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final tree = widget.tree;
    final rows = _rows();
    final colors = Theme.of(context).colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440, maxHeight: 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 10, 8, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.moving ? l.shelfMove : l.shelfFolders,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(context)
                        .closeButtonTooltip,
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            if (tree.folders.length > 5)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  decoration: InputDecoration(
                    hintText: l.contextMenuSearch,
                    prefixIcon: const Icon(Icons.search),
                    isDense: true,
                    filled: true,
                    border: OutlineInputBorder(
                      borderSide: BorderSide.none,
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  onChanged: (value) =>
                      setState(() => query = value.trim().toLowerCase()),
                ),
              ),
            Flexible(
              child: rows.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(l.shelfNoMatches),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final (id, depth) = rows[index];
                        final active = id == selected;
                        final hasChildren =
                            query.isEmpty &&
                            tree
                                .childrenOf(id)
                                .any((f) => f.id != widget.exclude);
                        final label = folderLabel(context, tree, id);
                        return Padding(
                          padding: EdgeInsetsDirectional.only(
                            start: math.min(5, depth) * 14.0,
                          ),
                          child: ListTile(
                            key: ValueKey('pick-folder-$id'),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            selected: active,
                            selectedTileColor: colors.primaryContainer,
                            selectedColor: colors.onPrimaryContainer,
                            leading: Icon(
                              id == 0
                                  ? Icons.local_library_outlined
                                  : active
                                  ? Icons.folder_open
                                  : Icons.folder_outlined,
                            ),
                            title: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: query.isNotEmpty || depth > 5
                                ? Text(
                                    _pathLabel(
                                      context,
                                      tree,
                                      tree.parentOf(id),
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  )
                                : null,
                            trailing: hasChildren && id != 0
                                ? IconButton(
                                    key: ValueKey('expand-folder-$id'),
                                    tooltip: label,
                                    icon: Icon(
                                      expanded.contains(id)
                                          ? Icons.expand_less
                                          : Icons.expand_more,
                                    ),
                                    onPressed: () => setState(() {
                                      if (!expanded.remove(id)) {
                                        expanded.add(id);
                                      }
                                    }),
                                  )
                                : active
                                ? const Icon(Icons.check, size: 20)
                                : null,
                            onTap: () {
                              if (!widget.moving) {
                                Navigator.pop(context, id);
                                return;
                              }
                              setState(() {
                                selected = id;
                                expanded.add(id);
                              });
                            },
                          ),
                        );
                      },
                    ),
            ),
            const SizedBox(height: 8),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  if (widget.moving) ...[
                    IconButton(
                      tooltip: l.shelfNewFolder,
                      icon: const Icon(Icons.create_new_folder_outlined),
                      onPressed: _newFolder,
                    ),
                    const Spacer(),
                    Flexible(
                      flex: 6,
                      child: FilledButton(
                        onPressed: selected == widget.current
                            ? null
                            : () => Navigator.pop(context, selected),
                        child: Text(l.shelfMoveHere),
                      ),
                    ),
                  ] else
                    Expanded(
                      child: TextButton.icon(
                        icon: const Icon(Icons.create_new_folder_outlined),
                        label: Text(l.shelfNewFolder),
                        onPressed: _newFolder,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Pick books without opening their source files, including cloud-only books.
Future<Set<int>?> pickShelfBooks(
  BuildContext context,
  ShelfTree tree,
  List<Book> books,
  int folder,
) {
  final l = L10n.of(context);
  final candidates = books
      .where((b) => tree.resolve(b.groupId) != folder)
      .toList();
  final selected = <int>{};
  var query = '';
  return showDialog<Set<int>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setLocal) {
        final matches = candidates
            .where(
              (b) =>
                  b.title.toLowerCase().contains(query) ||
                  b.author.toLowerCase().contains(query),
            )
            .toList();
        return Dialog(
          insetPadding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460, maxHeight: 570),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l.shelfAddExisting,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      TextField(
                        decoration: InputDecoration(
                          hintText: l.contextMenuSearch,
                          prefixIcon: const Icon(Icons.search),
                        ),
                        onChanged: (text) =>
                            setLocal(() => query = text.trim().toLowerCase()),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: matches.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(l.shelfNoMatches),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: matches.length,
                          itemBuilder: (context, index) {
                            final book = matches[index];
                            return CheckboxListTile(
                              key: ValueKey('pick-book-${book.id}'),
                              value: selected.contains(book.id),
                              title: Text(
                                book.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                _pathLabel(context, tree, book.groupId),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              onChanged: (on) => setLocal(() {
                                if (on == true) {
                                  selected.add(book.id);
                                } else {
                                  selected.remove(book.id);
                                }
                              }),
                            );
                          },
                        ),
                ),
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(l.commonCancel),
                    ),
                    FilledButton(
                      onPressed: selected.isEmpty
                          ? null
                          : () => Navigator.pop(context, selected),
                      child: Text('${l.shelfMoveHere} (${selected.length})'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        );
      },
    ),
  );
}
