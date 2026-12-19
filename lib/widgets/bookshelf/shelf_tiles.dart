import 'package:anx_reader/config/shared_preference_provider.dart';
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
    required this.preview,
    required this.open,
    required this.onAction,
    required this.onDrop,
  });

  final TbGroup folder;
  final int count;
  final List<Book> preview;
  final VoidCallback open;
  final ValueChanged<FolderAction> onAction;
  final ValueChanged<Book> onDrop;

  static double captionHeight(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(40).clamp(40, double.infinity);

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const radius = BorderRadius.all(Radius.circular(8));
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
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            onTap: open,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ExcludeSemantics(
                    child: _FolderPreview(books: preview, active: active),
                  ),
                ),
                const SizedBox(height: 5),
                SizedBox(
                  height: captionHeight(context),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Tooltip(
                              message: folder.name,
                              excludeFromSemantics: true,
                              child: Text(
                                folder.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13,
                                  height: 1.35,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l.bookSyncStatusBooksCount(count),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                height: 1.35,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 32,
                        child: PopupMenuButton<FolderAction>(
                          key: ValueKey('folder-menu-${folder.id}'),
                          tooltip: l.more,
                          padding: EdgeInsets.zero,
                          icon: Icon(
                            Icons.more_horiz,
                            size: 20,
                            color: colors.onSurfaceVariant,
                          ),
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
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _FolderPreview extends StatelessWidget {
  const _FolderPreview({required this.books, required this.active});

  final List<Book> books;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // Keep the frame translucent and the miniature covers at full opacity.
    return DecoratedBox(
      decoration: BoxDecoration(
        color: active
            ? colors.primaryContainer.withAlpha(160)
            : colors.surfaceContainerLowest.withAlpha(130),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: active ? colors.primary : colors.outlineVariant.withAlpha(155),
          width: active ? 2 : 0.8,
        ),
        boxShadow: [
          if (!Prefs().eInkMode)
            BoxShadow(
              color: colors.shadow.withAlpha(24),
              blurRadius: 7,
              blurStyle: BlurStyle.outer,
              offset: const Offset(0, 3),
            ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final gap = (box.maxWidth * 0.055).clamp(3.0, 10.0);
          final width = (box.maxWidth - 3 * gap) / 2;
          final height = (box.maxHeight - 3 * gap) / 2;
          if (width <= 0 || height <= 0) return const SizedBox.shrink();
          // Reuse decoded thumbnails across small desktop window resizes.
          final pixels =
              (width * MediaQuery.devicePixelRatioOf(context) / 16).ceil() * 16;
          return Stack(
            fit: StackFit.expand,
            children: [
              if (books.isEmpty && !active)
                Icon(
                  Icons.folder_outlined,
                  size: box.maxWidth * 0.42,
                  color: colors.primary.withAlpha(145),
                ),
              for (var i = 0; i < books.length; i++)
                PositionedDirectional(
                  start: gap + (i % 2) * (width + gap),
                  top: gap + (i ~/ 2) * (height + gap),
                  width: width,
                  height: height,
                  child: MediaQuery.withNoTextScaling(
                    child: BookCover(
                      book: books[i],
                      radius: 2,
                      cacheWidth: pixels,
                    ),
                  ),
                ),
              if (active)
                Center(
                  child: CircleAvatar(
                    radius: 18,
                    backgroundColor: colors.primary,
                    foregroundColor: colors.onPrimary,
                    child: const Icon(Icons.add_rounded),
                  ),
                ),
            ],
          );
        },
      ),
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
