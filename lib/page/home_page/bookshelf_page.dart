import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/widgets/common/async_skeleton_wrapper.dart';

import 'dart:io';
import 'dart:math' as math;

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/shelf_tree.dart';
import 'package:anx_reader/models/tb_group.dart';
import 'package:anx_reader/page/search/search_page.dart';
import 'package:anx_reader/providers/book_filters.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/tags.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:anx_reader/service/book.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/widgets/bookshelf/folder_dialogs.dart';
import 'package:anx_reader/widgets/bookshelf/shelf_filters.dart';
import 'package:anx_reader/widgets/bookshelf/shelf_tiles.dart';
import 'package:anx_reader/widgets/bookshelf/sync_button.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum _Add { files, existing, folder }

class BookshelfPage extends ConsumerStatefulWidget {
  const BookshelfPage({super.key, this.controller});
  final ScrollController? controller;

  @override
  ConsumerState<BookshelfPage> createState() => BookshelfPageState();
}

class BookshelfPageState extends ConsumerState<BookshelfPage> {
  static const _location = 'shelf-location';
  int? _current;
  bool _dragging = false;
  Set<int>? _selected;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _current ??=
        PageStorage.maybeOf(context)?.readState(context, identifier: _location)
            as int? ??
        0;
  }

  void _open(int id) {
    PageStorage.maybeOf(context)
        ?.writeState(context, id, identifier: _location);
    setState(() {
      _current = id;
      _selected = null;
    });
  }

  void _back(ShelfTree tree, int id) {
    if (_selected != null) {
      setState(() => _selected = null);
    } else if (id != 0) {
      _open(tree.parentOf(id));
    }
  }

  Future<void> _importBook(int folder) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: true,
      );
      if (result == null || !mounted) return;
      final files = [
        for (final file in result.files)
          if (file.path != null) File(file.path!),
      ];
      if (!mounted) return;
      clearShelfFilters(ref);
      importBookList(files, context, ref, folderId: folder);
    } catch (error) {
      if (mounted) {
        AnxToast.show(L10n.of(context).filePickerFailed(error.toString()));
      }
    }
  }

  Future<void> _new(
    ShelfTree tree,
    int parent, {
    Iterable<int> books = const [],
  }) async {
    final name = await askFolderName(context, tree, parent);
    if (!mounted || name == null) return;
    final id = await editShelf(
      context,
      ref,
      (dao) => dao.create(parent, name, books: books),
    );
    if (!mounted || id == null) return;
    clearShelfFilters(ref);
    _open(id);
  }

  Future<void> _moveBooks(Iterable<int> ids, int folder) async {
    final ok = await editShelf(context, ref, (dao) async {
      await dao.moveBooks(ids, folder);
      return true;
    });
    if (mounted && ok == true) setState(() => _selected = null);
  }

  Future<void> _moveSelection(ShelfTree tree, int current, Set<int> ids) async {
    final target = await pickShelfFolder(context, tree, current, moving: true);
    if (!mounted || target == null) return;
    await _moveBooks(ids, target);
  }

  Future<void> _addExisting(
    ShelfTree tree,
    List<Book> books,
    int current,
  ) async {
    final ids = await pickShelfBooks(context, tree, books, current);
    if (!mounted || ids == null) return;
    await _moveBooks(ids, current);
  }

  Future<void> _folderAction(
    ShelfTree tree,
    TbGroup folder,
    FolderAction action,
  ) async {
    final l = L10n.of(context);
    final id = folder.id;
    switch (action) {
      case FolderAction.rename:
        final name = await askFolderName(
          context,
          tree,
          tree.parentOf(id),
          rename: id,
        );
        if (!mounted || name == null) return;
        await editShelf(context, ref, (dao) => dao.rename(id, name));
      case FolderAction.move:
        final target = await pickShelfFolder(
          context,
          tree,
          tree.parentOf(id),
          moving: true,
          exclude: id,
        );
        if (!mounted || target == null) return;
        await editShelf(context, ref, (dao) => dao.move(id, target));
      case FolderAction.dissolve:
        final yes = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(
              '${l.commonDissolve} “${folder.name}”',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            content: Text(l.shelfDissolveMessage),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(l.commonCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l.commonDissolve),
              ),
            ],
          ),
        );
        if (!mounted || yes != true) return;
        await editShelf(context, ref, (dao) => dao.dissolve(id));
    }
  }

  Widget _toolbar(
    ShelfTree tree,
    int current,
    List<Book> books,
    bool filtered,
  ) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final components = ui.AnxTheme.maybeOf(context);
    final searchRadius = components?.corners(22) ?? BorderRadius.circular(22);
    final actions = {
      _Add.files: (Icons.file_upload_outlined, l.shelfImport),
      if (current != 0 && books.length > tree.booksIn(current).length)
        _Add.existing: (Icons.drive_file_move_outlined, l.shelfAddExisting),
      _Add.folder: (Icons.create_new_folder_outlined, l.shelfNewFolder),
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 370;
        return Row(
          children: [
            if (narrow)
              IconButton(
                key: const ValueKey('shelf-folders'),
                icon: const ui.AnxLineIcon(ui.AnxGlyph.folders),
                tooltip: l.shelfFolders,
                onPressed: () => _browse(tree, current),
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * 0.35,
                ),
                child: FilledButton.tonal(
                  key: const ValueKey('shelf-folders'),
                  onPressed: () => _browse(tree, current),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 8, 0),
                    minimumSize: const Size(48, 40),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const ui.AnxLineIcon(ui.AnxGlyph.folders, size: 20),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          l.shelfFolders,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const ui.AnxLineIcon(ui.AnxGlyph.down, size: 18),
                    ],
                  ),
                ),
              ),
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Material(
                    color:
                        components?.panel ??
                        colors.surfaceContainerHigh.withAlpha(180),
                    shape: RoundedRectangleBorder(
                      borderRadius: searchRadius,
                      side: BorderSide(
                        color: components?.line ?? colors.outlineVariant,
                        width: components?.ink == true ? 1.4 : .8,
                      ),
                    ),
                    child: InkWell(
                      borderRadius: searchRadius,
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const SearchPage()),
                      ),
                      child: Container(
                        height: 40,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Row(
                          children: [
                            ui.AnxLineIcon(
                              ui.AnxGlyph.search,
                              color: colors.onSurfaceVariant,
                              size: 20,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                l.searchBooksOrNotes,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                            if (EnvVar.enableAIFeature)
                              IconButton(
                                key: const ValueKey('shelf-ai-settings'),
                                tooltip: l.findSettingsWithAi,
                                visualDensity: VisualDensity.compact,
                                icon: ui.AnxLineIcon(
                                  ui.AnxGlyph.spark,
                                  size: 18,
                                  color: colors.primary,
                                ),
                                onPressed: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        const SearchPage(settingsOnly: true),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SyncButton(),
            IconButton(
              key: const ValueKey('shelf-filter'),
              icon: Badge(
                isLabelVisible: filtered,
                child: const ui.AnxLineIcon(ui.AnxGlyph.sliders),
              ),
              tooltip: l.shelfFilters,
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const ShelfFilters(),
              ),
            ),
            PopupMenuButton<_Add>(
              key: const ValueKey('shelf-add'),
              tooltip: l.shelfImport,
              icon: const ui.AnxLineIcon(ui.AnxGlyph.add),
              itemBuilder: (context) => [
                for (final item in actions.entries)
                  PopupMenuItem(
                    value: item.key,
                    child: Row(
                      children: [
                        Icon(item.value.$1, size: 21),
                        const SizedBox(width: 12),
                        Flexible(child: Text(item.value.$2)),
                      ],
                    ),
                  ),
              ],
              onSelected: (action) {
                switch (action) {
                  case _Add.files:
                    _importBook(current);
                  case _Add.existing:
                    _addExisting(tree, books, current);
                  case _Add.folder:
                    _new(tree, current);
                }
              },
            ),
          ],
        );
      },
    );
  }

  Future<void> _browse(ShelfTree tree, int current) async {
    final id = await pickShelfFolder(context, tree, current);
    if (!mounted || id == null) return;
    if (tree[id] == null && id != 0) clearShelfFilters(ref);
    _open(id);
  }

  Widget _selectionBar(ShelfTree tree, int id, List<Book> books) {
    final l = L10n.of(context);
    final ids = books.map((b) => b.id).toSet();
    final selected = _selected!.intersection(ids);
    final all = selected.length == ids.length;
    return Row(
      children: [
        IconButton(
          icon: const ui.AnxLineIcon(ui.AnxGlyph.close),
          tooltip: l.commonCancel,
          onPressed: () => setState(() => _selected = null),
        ),
        IconButton(
          icon: Icon(all ? Icons.deselect : Icons.select_all),
          tooltip: all
              ? l.commonReset
              : MaterialLocalizations.of(context).selectAllButtonLabel,
          onPressed: () => setState(() => _selected = all ? {} : ids),
        ),
        Expanded(
          child: Text(
            l.importNBooksSelected(selected.length),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        IconButton(
          icon: const Icon(Icons.create_new_folder_outlined),
          tooltip: l.shelfNewFolder,
          onPressed: selected.isEmpty
              ? null
              : () => _new(tree, id, books: selected),
        ),
        FilledButton(
          key: const ValueKey('move-selection'),
          onPressed: selected.isEmpty
              ? null
              : () => _moveSelection(tree, id, selected),
          child: Text(l.shelfMove),
        ),
      ],
    );
  }

  Widget _locationBar(ShelfTree tree, int id, List<Book> books, bool filtered) {
    final l = L10n.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        return Row(
          children: [
            Expanded(
              child: ShelfBreadcrumb(
                tree: tree,
                current: id,
                open: _open,
                moveBook: (book, target) => _moveBooks([book.id], target),
              ),
            ),
            if (filtered)
              IconButton(
                key: const ValueKey('clear-filters'),
                tooltip: l.commonReset,
                onPressed: () => clearShelfFilters(ref),
                icon: const Icon(Icons.filter_alt_off_outlined),
              ),
            if (constraints.maxWidth > 520)
              TextButton.icon(
                key: const ValueKey('new-folder'),
                icon: const Icon(Icons.create_new_folder_outlined, size: 20),
                label: Text(l.shelfNewFolder),
                onPressed: () => _new(tree, id),
              )
            else
              IconButton(
                key: const ValueKey('new-folder'),
                icon: const Icon(Icons.create_new_folder_outlined),
                tooltip: l.shelfNewFolder,
                onPressed: () => _new(tree, id),
              ),
            if (books.isNotEmpty)
              IconButton(
                key: const ValueKey('select-books'),
                tooltip: l.shelfSelect,
                icon: const ui.AnxLineIcon(ui.AnxGlyph.check),
                onPressed: () => setState(() => _selected = {}),
              ),
          ],
        );
      },
    );
  }

  Widget _empty(ShelfTree tree, List<Book> books, int id, bool filtered) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 72),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              filtered
                  ? Icons.search_off
                  : id == 0
                  ? Icons.auto_stories_outlined
                  : Icons.folder_open_rounded,
              size: 48,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 14),
            Text(
              filtered
                  ? l.shelfNoMatches
                  : id == 0
                  ? l.bookshelfTips_1
                  : l.shelfEmpty,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 14),
            if (filtered)
              TextButton(
                onPressed: () => clearShelfFilters(ref),
                child: Text(l.commonReset),
              )
            else
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                runSpacing: 4,
                children: [
                  if (books.isNotEmpty)
                    FilledButton.icon(
                      icon: const Icon(Icons.drive_file_move_outlined),
                      onPressed: () => _addExisting(tree, books, id),
                      label: Text(l.shelfAddExisting),
                    ),
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.file_upload_outlined),
                    onPressed: () => _importBook(id),
                    label: Text(l.shelfImport),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _grid(ShelfTree tree, List<Book> books, int id, bool filtered) {
    final folders = tree
        .childrenOf(id)
        .where((f) => !filtered || tree.countIn(f.id) > 0)
        .toList();
    final local = tree.booksIn(id);
    if (folders.isEmpty && local.isEmpty) {
      return _empty(tree, books, id, filtered);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final text = MediaQuery.textScalerOf(context);
        final inset = constraints.maxWidth >= 540 ? 20.0 : 14.0;
        final available = constraints.maxWidth - inset * 2;
        final spacing = constraints.maxWidth < 450 ? 14.0 : 20.0;
        final bookColumns = math.max(
          1,
          (available + spacing) ~/ Prefs().bookCoverWidth.clamp(80, 260),
        );
        final width = (available - (bookColumns - 1) * spacing) / bookColumns;
        final coverHeight = width * 1.52;
        return CustomScrollView(
          key: PageStorageKey('shelf-$id'),
          controller: widget.controller,
          slivers: [
            if (folders.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 6, inset, 6),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: bookColumns,
                    mainAxisExtent:
                        coverHeight +
                        5 +
                        ShelfFolderTile.captionHeight(context),
                    crossAxisSpacing: spacing,
                    mainAxisSpacing: 16,
                  ),
                  itemCount: folders.length,
                  itemBuilder: (context, index) {
                    final folder = folders[index];
                    return ShelfFolderTile(
                      key: ValueKey('folder-${folder.id}'),
                      folder: folder,
                      count: tree.countIn(folder.id),
                      preview: tree.previewIn(folder.id),
                      open: () => _open(folder.id),
                      onAction: (action) => _folderAction(tree, folder, action),
                      onDrop: (book) => _moveBooks([book.id], folder.id),
                    );
                  },
                ),
              ),
            if (local.isNotEmpty && folders.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(inset, 16, inset, 4),
                  child: Text(
                    L10n.of(context).books,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              ),
            if (local.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(inset, 10, inset, 0),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: bookColumns,
                    mainAxisExtent: coverHeight + text.scale(58) + 5,
                    mainAxisSpacing: 18,
                    crossAxisSpacing: spacing,
                  ),
                  itemCount: local.length,
                  itemBuilder: (context, index) {
                    final book = local[index];
                    return ShelfBookTile(
                      key: ValueKey('book-${book.id}'),
                      book: book,
                      selection: _selected?.contains(book.id),
                      onSelect: () => setState(() {
                        if (!_selected!.remove(book.id)) {
                          _selected!.add(book.id);
                        }
                      }),
                      onPair: (other) =>
                          _new(tree, id, books: [book.id, other.id]),
                    );
                  },
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 100)),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final folders = ref.watch(groupDaoProvider);
    final library = ref.watch(bookListProvider);
    final groups = folders.value;
    final books = library.value;
    if (groups == null || books == null) {
      if (folders.hasError || library.hasError) {
        return Center(
          child: TextButton.icon(
            onPressed: () {
              ref.invalidate(groupDaoProvider);
              ref.invalidate(bookListProvider);
            },
            icon: const Icon(Icons.refresh),
            label: Text(L10n.of(context).commonRetry),
          ),
        );
      }
      return const Center(child: SizedBox(width: 160, child: ReaderSkeleton()));
    }
    final filtered =
        ref.watch(readingStatusFilterProvider) != ReadingStatusFilter.none ||
        ref.watch(tagSelectionProvider).isNotEmpty;
    final tree = ShelfTree(groups, books);
    final id = tree.resolve(_current);
    final selecting = _selected != null;
    final colors = Theme.of(context).colorScheme;
    final handleBack = id != 0 || selecting;
    return PopScope(
      canPop: !handleBack,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && handleBack) _back(tree, id);
      },
      child: CallbackShortcuts(
        bindings: {
          if (handleBack)
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                _back(tree, id),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: colors.surface,
            body: SafeArea(
              bottom: false,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 6, 8, 2),
                    child: SizedBox(
                      height: 50,
                      child: selecting
                          ? _selectionBar(tree, id, tree.booksIn(id))
                          : _toolbar(tree, id, books, filtered),
                    ),
                  ),
                  if (!selecting)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: _locationBar(tree, id, tree.booksIn(id), filtered),
                    ),
                  Expanded(
                    child: DropTarget(
                      onDragDone: (detail) async {
                        setState(() => _dragging = false);
                        try {
                          final files = [
                            for (final file in detail.files) File(file.path),
                          ];
                          if (!mounted) return;
                          clearShelfFilters(ref);
                          importBookList(
                            files,
                            this.context,
                            ref,
                            folderId: id,
                          );
                        } catch (error) {
                          if (mounted) {
                            AnxToast.show(
                              L10n.of(this.context)
                                  .filePickerFailed(error.toString()),
                            );
                          }
                        }
                      },
                      onDragEntered: (_) => setState(() => _dragging = true),
                      onDragExited: (_) => setState(() => _dragging = false),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _grid(tree, books, id, filtered),
                          if (_dragging)
                            ColoredBox(
                              color: colors.surface.withAlpha(220),
                              child: Center(
                                child: Text(
                                  L10n.of(context).bookshelfDragging,
                                  style: Theme.of(context).textTheme.titleLarge,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
