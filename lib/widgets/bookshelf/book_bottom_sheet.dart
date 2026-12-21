import 'package:anx_reader/service/local_library/files.dart';
import 'package:anx_reader/service/library_files.dart';

import 'dart:io';
import 'dart:math';

import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/shelf_tree.dart';
import 'package:anx_reader/page/book_detail.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:anx_reader/service/convert_to_epub/txt/convert_from_txt.dart';
import 'package:anx_reader/service/md5_service.dart';
import 'package:anx_reader/service/book.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart' show token;
import 'package:anx_reader/widgets/bookshelf/vault_book_actions.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/utils/share_file.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/widgets/bookshelf/book_cover.dart';
import 'package:anx_reader/widgets/bookshelf/folder_dialogs.dart';
import 'package:anx_reader/widgets/bookshelf/pdf_conversion.dart';
import 'package:anx_reader/widgets/delete_confirm.dart';
import 'package:anx_reader/widgets/icon_and_text.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:iconsx_plus/iconsx_plus.dart';
import 'package:path/path.dart' as p;

class BookBottomSheet extends ConsumerWidget {
  const BookBottomSheet({super.key, required this.book, this.compact = false});

  final Book book;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FutureBuilder<bool>(
      future: ref
          .watch(libraryFilesProvider)
          .local(book.fileFullPath, edition: '${book.id}/${book.md5 ?? ""}'),
      builder: (context, result) => _actions(
        context,
        ref,
        result.connectionState == ConnectionState.done ? result.data : null,
      ),
    );
  }

  Widget _actions(BuildContext context, WidgetRef ref, bool? local) {
    Future<void> moveBook() async {
      final tree = ShelfTree(await ref.read(shelfFoldersProvider).all());
      if (!context.mounted) return;
      final target = await pickShelfFolder(
        context,
        tree,
        book.groupId,
        moving: true,
      );
      if (!context.mounted || target == null) return;
      final moved = await editShelf(context, ref, (dao) async {
        await dao.moveBooks([book.id], target);
        return true;
      });
      if (moved == true && context.mounted) Navigator.pop(context);
    }

    Future<void> handleDelete(BuildContext context) async {
      final books = ref.read(bookListProvider.notifier);
      Navigator.pop(context);
      await bookDao.updateBook(
        Book(
          id: book.id,
          title: book.title,
          coverPath: book.coverPath,
          filePath: book.filePath,
          lastReadPosition: book.lastReadPosition,
          readingPercentage: book.readingPercentage,
          author: book.author,
          isDeleted: true,
          description: book.description,
          rating: book.rating,
          md5: book.md5,
          createTime: book.createTime,
          updateTime: DateTime.now(),
        ),
      );
      LibraryFiles.instance.invalidate(book.fileFullPath);
      books.refresh();
      for (final path in [book.fileFullPath, book.coverFullPath]) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
      VaultSession.device.schedule();
    }

    void handleDetail(BuildContext context) {
      Navigator.pop(context);
      Navigator.push(
        context,
        MaterialPageRoute(builder: (context) => BookDetail(book: book)),
      );
    }

    Future<void> handleLocalFile() async {
      final action = local == true
          ? await confirmLocalRemoval(context, book.title)
          : BookAction.download;
      if (!context.mounted || action == null) return;
      final success = await runBookTransfer(context, book, action);
      if (success && context.mounted) Navigator.pop(context);
    }

    Future<void> handleShare() async {
      await shareFile(
        title: '${book.title}.${book.filePath.split('.').last}',
        filePath: book.fileFullPath,
      );
    }

    String formatSize(int bytes) {
      if (bytes <= 0) return '0 B';
      const suffixes = ['B', 'KB', 'MB', 'GB', 'TB'];
      var i = (log(bytes) / log(1024)).floor();
      return '${(bytes / pow(1024, i)).toStringAsFixed(2)} ${suffixes[i]}';
    }

    Future<void> handleReplace(BuildContext context) async {
      FilePickerResult? result;
      try {
        result = await FilePicker.platform.pickFiles(
          type: FileType.any,
          allowMultiple: false,
        );
      } catch (e) {
        if (!context.mounted) return;
        AnxToast.show(L10n.of(context).filePickerFailed(e.toString()));
        return;
      }

      if (result == null || !context.mounted) return;
      PlatformFile newFile = result.files.first;
      String extension = p
          .extension(newFile.name)
          .replaceAll('.', '')
          .toLowerCase();
      if (!allowBookExtensions.contains(extension)) {
        AnxToast.show(
          L10n.of(context).bookBottomSheetUnsupportedFileFormat(extension),
        );
        return;
      }

      File newFileObj = File(newFile.path!);

      if (!context.mounted) return;

      int newSize = await newFileObj.length();
      int oldSize = 0;
      if (await File(book.fileFullPath).exists()) {
        oldSize = await File(book.fileFullPath).contentLength();
      }

      bool? confirm = await SmartDialog.show(
        builder: (context) => AlertDialog(
          title: Text(L10n.of(context).commonAttention),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                L10n.of(context)
                    .bookBottomSheetOriginalFileSize(formatSize(oldSize)),
              ),
              Text(
                L10n.of(context)
                    .bookBottomSheetNewFileSize(formatSize(newSize)),
              ),
              const SizedBox(height: 10),
              Text(
                L10n.of(context).bookBottomSheetReplaceWarning,
                style: const TextStyle(color: Colors.red),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                SmartDialog.dismiss(result: false);
              },
              child: Text(L10n.of(context).commonCancel),
            ),
            TextButton(
              onPressed: () {
                SmartDialog.dismiss(result: true);
              },
              child: Text(L10n.of(context).commonConfirm),
            ),
          ],
        ),
      );

      if (confirm != true) return;

      Directory? workspace;
      try {
        String extension = p.extension(newFile.name);
        File fileToProcess = newFileObj;

        // Convert TXT to EPUB if needed
        if (extension.toLowerCase() == '.txt') {
          workspace = await LibraryObjects.current?.root.createTemp(
            '.anx-import-',
          );
          fileToProcess = await convertFromTxt(
            newFileObj,
            workspace: workspace,
          );
          extension = '.epub';
        }

        String title = book.title;
        String nameWithoutExtension =
            '${title.length > 20 ? title.substring(0, 20) : title}-${DateTime.now().millisecondsSinceEpoch}'
                .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
                .replaceAll('\n', '')
                .replaceAll('\r', '')
                .trim();
        final newFileName = LibraryObjects.current == null
            ? '$nameWithoutExtension$extension'
            : '${token()}$extension';
        String newRelativePath = 'file/$newFileName';
        String newDestPath = getBasePath(newRelativePath);

        // Copy new file
        await fileToProcess.copyContent(File(newDestPath));

        // Calculate MD5
        String? newMd5 = await MD5Service.calculateFileMd5(newDestPath);

        // Update DB
        await bookDao.updateBook(
          book.copyWith(
            filePath: newRelativePath,
            md5: newMd5,
            updateTime: DateTime.now(),
          ),
        );

        LibraryFiles.instance.invalidate(book.fileFullPath);
        LibraryFiles.instance.invalidate(newDestPath);
        // Delete old file if path is different
        if (book.fileFullPath != newDestPath) {
          final oldFile = File(book.fileFullPath);
          if (await oldFile.exists()) {
            await oldFile.delete();
          }
        }

        // Clean up temporary file if TXT conversion happened
        if (fileToProcess != newFileObj) {
          if (await fileToProcess.exists()) {
            await fileToProcess.delete();
          }
        }

        VaultSession.device.schedule();
        if (!context.mounted) return;
        ref.read(bookListProvider.notifier).refresh();
        Navigator.pop(context);
      } catch (e) {
        if (!context.mounted) return;
        AnxToast.show(
          L10n.of(context).bookBottomSheetReplaceFailed(e.toString()),
        );
      } finally {
        if (workspace != null && await workspace.exists()) {
          await workspace.delete(recursive: true);
        }
      }
    }

    final actions = [
      if (p.extension(book.filePath).toLowerCase() == '.pdf')
        {
          "icon": Icons.auto_stories_outlined,
          "text": '转换为 EPUB',
          "onTap": () async {
            final success = await convertShelfPdf(context, ref, book);
            if (success && context.mounted) Navigator.pop(context);
          },
        },
      if (local == true)
        {
          "icon": EvaIcons.share,
          "text": L10n.of(context).shareFile,
          "onTap": () => handleShare(),
        },
      {
        "icon": EvaIcons.refresh,
        "text": L10n.of(context).bookBottomSheetReplaceFile,
        "onTap": () => handleReplace(context),
      },
      if (local != null)
        {
          "icon": local
              ? Icons.phonelink_erase_outlined
              : Icons.cloud_download_outlined,
          "text": local ? '仅删除本地文件' : '下载原书',
          "onTap": handleLocalFile,
        },
      {
        "icon": EvaIcons.more_vertical,
        "text": L10n.of(context).notesPageDetail,
        "onTap": () => handleDetail(context),
      },
    ];

    if (compact) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.drive_file_move_outlined),
            title: Text(L10n.of(context).shelfMove),
            onTap: moveBook,
          ),
          for (final action in actions)
            ListTile(
              leading: Icon(action['icon'] as IconData),
              title: Text(action['text'] as String),
              onTap: () => (action['onTap'] as Function())(),
            ),
          DeleteConfirm(
            useTextButton: true,
            delete: () => handleDelete(context),
          ),
        ],
      );
    }
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          BookCover(book: book, width: 40, height: 60),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              book.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          IconAndText(
            icon: const Icon(Icons.drive_file_move_outlined),
            text: L10n.of(context).shelfMove,
            onTap: moveBook,
          ),
          DeleteConfirm(
            delete: () {
              handleDelete(context);
            },
            deleteIcon: IconAndText(
              icon: const Icon(EvaIcons.trash),
              text: L10n.of(context).commonDelete,
            ),
            confirmIcon: IconAndText(
              icon: const Icon(EvaIcons.checkmark_circle_2, color: Colors.red),
              text: L10n.of(context).commonConfirm,
            ),
          ),
          PopupMenuButton(
            itemBuilder: (context) {
              return actions.map((action) {
                return PopupMenuItem(
                  onTap: () {
                    (action["onTap"] as Function())();
                  },
                  child: Row(
                    children: [
                      Icon(action["icon"] as IconData),
                      const SizedBox(width: 8),
                      Text(action["text"] as String),
                    ],
                  ),
                );
              }).toList();
            },
            child: IconAndText(
              icon: const Icon(EvaIcons.more_vertical),
              text: L10n.of(context).more,
            ),
          ),
        ],
      ),
    );
  }
}
