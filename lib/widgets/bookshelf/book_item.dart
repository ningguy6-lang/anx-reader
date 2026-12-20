import 'package:anx_reader/widgets/bookshelf/shelf_menu.dart';
import 'package:anx_reader/service/library_files.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/service/book.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/widgets/bookshelf/book_bottom_sheet.dart';
import 'package:anx_reader/widgets/bookshelf/book_cover.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class BookItem extends ConsumerWidget {
  const BookItem({super.key, required this.book});

  final Book book;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final files = ref.watch(libraryFilesProvider);
    Future<void> handleLongPress(BuildContext context) async {
      showModalBottomSheet(
        context: context,
        builder: (BuildContext context) {
          return BookBottomSheet(book: book);
        },
      );
    }

    return ShelfMenu(
      open: () => pushToReadingPage(ref, context, book),
      onHold: () => handleLongPress(context),
      onMenu: (point) {
        showMenu<void>(
          context: context,
          position: shelfMenuPosition(context, point),
          items: [_BookMenuEntry(book)],
        );
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Hero(
              tag: book.coverFullPath,
              child: Container(
                decoration: BoxDecoration(
                  boxShadow: [
                    if (!Prefs().eInkMode)
                      BoxShadow(
                        color: Colors.black.withAlpha(32),
                        blurRadius: 9,
                        offset: const Offset(0, 3),
                      ),
                  ],
                ),
                child: Row(
                  children: [Expanded(child: BookCover(book: book))],
                ),
              ),
            ),
          ),
          const SizedBox(height: 5),
          SizedBox(
            height: MediaQuery.textScalerOf(context).scale(58),
            child: Column(
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          height: 1.35,
                        ),
                      ),
                    ),
                    ListenableBuilder(
                      listenable: VaultSession.device,
                      builder: (context, _) => FutureBuilder<bool>(
                        future: files.local(
                          book.fileFullPath,
                          edition: '${book.id}/${book.md5 ?? ""}',
                        ),
                        builder: (context, result) =>
                            result.connectionState != ConnectionState.done
                            ? const SizedBox.shrink()
                            : result.hasError
                            ? Tooltip(
                                message: L10n.of(context).storageFailure,
                                child: const Icon(
                                  Icons.error_outline,
                                  size: 18,
                                ),
                              )
                            : result.data == false
                            ? Tooltip(
                                message: L10n.of(context).bookNotDownloaded,
                                child: const Icon(
                                  Icons.cloud_download_outlined,
                                  size: 18,
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        book.author,
                        style: const TextStyle(
                          fontSize: 11,
                          height: 1.35,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    Text(
                      '${(book.readingPercentage * 100).toStringAsFixed(0)}%',
                      style: const TextStyle(
                        fontSize: 11,
                        height: 1.35,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BookMenuEntry extends PopupMenuEntry<void> {
  const _BookMenuEntry(this.book);
  final Book book;
  @override
  double get height => 336;
  @override
  bool represents(void value) => false;
  @override
  State<_BookMenuEntry> createState() => _BookMenuEntryState();
}

class _BookMenuEntryState extends State<_BookMenuEntry> {
  @override
  Widget build(BuildContext context) =>
      BookBottomSheet(book: widget.book, compact: true);
}
