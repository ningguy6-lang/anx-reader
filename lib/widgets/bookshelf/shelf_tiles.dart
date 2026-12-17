import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/shelf_tree.dart';
import 'package:anx_reader/models/tb_group.dart';
import 'package:anx_reader/utils/platform_utils.dart';
import 'package:anx_reader/widgets/bookshelf/book_cover.dart';
import 'package:anx_reader/widgets/bookshelf/book_item.dart';
import 'package:anx_reader/widgets/bookshelf/folder_dialogs.dart';
import 'package:flutter/material.dart';

enum FolderAction { rename, move, dissolve }

class ShelfBreadcrumb extends StatelessWidget {
  const ShelfBreadcrumb({
    super.key,
    required this.tree,
    required this.current,
    required this.open,
    required this.moveBook,
  });

  final ShelfTree tree;
  final int current;
  final ValueChanged<int> open;
  final void Function(Book, int) moveBook;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final path = tree.pathTo(current);
    return Row(
      children: [
        if (current != 0)
          IconButton(
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            onPressed: () => open(tree.parentOf(current)),
            icon: const Icon(Icons.arrow_back, size: 22),
          ),
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: SingleChildScrollView(
              key: ValueKey('path-$current'),
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Row(
                children: [
                  for (final id in path) ...[
                    if (id != 0)
                      Icon(
                        Icons.chevron_right,
                        color: theme.colorScheme.outline,
                        size: 18,
                      ),
                    if (id == current)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.sizeOf(context).width * 0.45,
                          ),
                          child: Text(
                            folderLabel(context, tree, id),
                            key: const ValueKey('current-folder'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      )
                    else
                      DragTarget<Book>(
                        onAcceptWithDetails: (value) =>
                            moveBook(value.data, id),
                        builder: (context, dragging, _) => TextButton(
                          key: ValueKey('crumb-$id'),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(44, 44),
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            backgroundColor: dragging.isEmpty
                                ? null
                                : theme.colorScheme.primaryContainer,
                          ),
                          onPressed: () => open(id),
                          child: Text(folderLabel(context, tree, id)),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class ShelfFolderTile extends StatelessWidget {
  const ShelfFolderTile({
    super.key,
    required this.folder,
    required this.count,
    required this.open,
    required this.onAction,
    required this.onDrop,
  });

  final TbGroup folder;
  final int count;
  final VoidCallback open;
  final ValueChanged<FolderAction> onAction;
  final ValueChanged<Book> onDrop;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const radius = BorderRadius.all(Radius.circular(16));
    final actions = {
      FolderAction.rename: (Icons.edit_outlined, l.shelfRename),
      FolderAction.move: (Icons.drive_file_move_outlined, l.shelfMove),
      FolderAction.dissolve: (Icons.folder_delete_outlined, l.commonDissolve),
    };

    return DragTarget<Book>(
      onAcceptWithDetails: (details) => onDrop(details.data),
      builder: (context, dragging, _) {
        final active = dragging.isNotEmpty;
        return Material(
          color: active ? colors.primaryContainer : colors.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(
              color: active
                  ? colors.primary
                  : colors.outlineVariant.withAlpha(135),
            ),
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: open,
            child: Row(
              children: [
                const SizedBox(width: 14),
                Icon(
                  active ? Icons.folder_open_rounded : Icons.folder_rounded,
                  size: 34,
                  color: colors.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        folder.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l.bookSyncStatusBooksCount(count),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<FolderAction>(
                  key: ValueKey('folder-menu-${folder.id}'),
                  tooltip: l.more,
                  icon: Icon(Icons.more_horiz, color: colors.onSurfaceVariant),
                  onSelected: onAction,
                  itemBuilder: (context) => [
                    for (final action in actions.entries)
                      PopupMenuItem(
                        value: action.key,
                        child: Row(
                          children: [
                            Icon(action.value.$1, size: 20),
                            const SizedBox(width: 12),
                            Flexible(child: Text(action.value.$2)),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class ShelfBookTile extends StatelessWidget {
  const ShelfBookTile({
    super.key,
    required this.book,
    required this.selection,
    required this.onSelect,
    required this.onPair,
  });

  final Book book;
  final bool? selection;
  final VoidCallback onSelect;
  final ValueChanged<Book> onPair;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final child = BookItem(book: book);
    if (selection != null) {
      return Semantics(
        selected: selection,
        button: true,
        child: InkWell(
          onTap: onSelect,
          child: Stack(
            fit: StackFit.expand,
            children: [
              IgnorePointer(child: child),
              if (selection!)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primary.withAlpha(25),
                    border: Border.all(color: colors.primary, width: 2),
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              PositionedDirectional(
                end: 6,
                top: 6,
                child: Material(
                  color: colors.surface,
                  shape: const CircleBorder(),
                  child: Icon(
                    selection! ? Icons.check_circle : Icons.circle_outlined,
                    color: colors.primary,
                    size: 26,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (!AnxPlatform.isDesktop) return child;
    return DragTarget<Book>(
      onWillAcceptWithDetails: (data) => data.data.id != book.id,
      onAcceptWithDetails: (details) => onPair(details.data),
      builder: (context, dragging, _) => Draggable<Book>(
        data: book,
        maxSimultaneousDrags: 1,
        feedback: Material(
          color: Colors.transparent,
          child: SizedBox(width: 82, height: 120, child: BookCover(book: book)),
        ),
        childWhenDragging: const SizedBox.shrink(),
        child: Stack(
          fit: StackFit.expand,
          children: [
            child,
            if (dragging.isNotEmpty)
              ColoredBox(
                color: colors.primaryContainer.withAlpha(212),
                child: Icon(
                  Icons.create_new_folder_outlined,
                  color: colors.primary,
                  size: 38,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
