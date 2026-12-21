import 'package:anx_reader/service/local_library/files.dart';
import 'package:anx_reader/service/tts/tts_handler.dart';
import 'package:anx_reader/service/library_files.dart';
import 'package:anx_reader/page/reader_handle.dart';

import 'dart:io';
import 'dart:convert';

import 'package:anx_reader/service/book_player/import_session.dart';
import 'package:anx_reader/service/book_cover.dart';
import 'package:anx_reader/utils/get_path/get_temp_dir.dart';
import 'package:uuid/uuid.dart';

import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/dao/theme.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/current_reading_state.dart';
import 'package:anx_reader/page/home_page.dart';
import 'package:anx_reader/page/iap_page.dart';
import 'package:anx_reader/providers/ai_chat.dart';
import 'package:anx_reader/providers/chapter_content_bridge.dart';
import 'package:anx_reader/providers/current_reading.dart';
import 'package:anx_reader/providers/iap.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/toc_search.dart';
import 'package:anx_reader/service/convert_to_epub/txt/convert_from_txt.dart';
import 'package:anx_reader/service/md5_service.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/library.dart' show fillCloudBook;
import 'package:anx_reader/widgets/bookshelf/vault_book_actions.dart';
import 'package:anx_reader/utils/webView/anx_headless_webview.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/page/reading_page.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/utils/webView/generate_url.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'book_player/book_player_server.dart';

final allowBookExtensions = ["epub", "mobi", "azw3", "fb2", "txt", "pdf"];

/// Original files are borrowed, including duplicates and unsupported entries.
void importBookList(
  List<File> fileList,
  BuildContext context,
  WidgetRef ref, {
  int folderId = 0,
}) {
  List<File> supportedFiles = fileList.where((file) {
    return allowBookExtensions.contains(
      file.path.split('.').last.toLowerCase(),
    );
  }).toList();

  List<File> unsupportedFiles = fileList.where((file) {
    return !allowBookExtensions.contains(
      file.path.split('.').last.toLowerCase(),
    );
  }).toList();

  _checkDuplicatesAndShowDialog(
    supportedFiles,
    unsupportedFiles,
    fileList,
    context,
    ref,
    folderId,
  );
}

void _checkDuplicatesAndShowDialog(
  List<File> supportedFiles,
  List<File> unsupportedFiles,
  List<File> fileList,
  BuildContext context,
  WidgetRef ref,
  int folderId,
) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final dialog = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text(L10n.of(context).md5Calculating),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(L10n.of(context).md5Calculating),
        ],
      ),
    ),
  );

  nav.push(dialog);
  try {
    final filePaths = supportedFiles.map((f) => f.path).toList();
    final checkResults = await MD5Service.checkImportFiles(filePaths);
    if (!dialog.isActive) return;
    nav.removeRoute(dialog);
    if (!context.mounted) return;

    List<File> duplicateFiles = [];
    List<File> uniqueFiles = [];
    Map<String, Book> duplicateInfo = {};

    for (int i = 0; i < supportedFiles.length; i++) {
      final file = supportedFiles[i];
      final result = checkResults[i];

      if (result.isDuplicate && result.duplicateBook != null) {
        duplicateFiles.add(file);
        duplicateInfo[file.path] = result.duplicateBook!;
      } else {
        uniqueFiles.add(file);
      }
    }

    _showImportDialog(
      uniqueFiles,
      duplicateFiles,
      duplicateInfo,
      unsupportedFiles,
      fileList,
      ref,
      folderId,
    );
  } catch (e) {
    if (!dialog.isActive) return;
    nav.removeRoute(dialog);
    if (!context.mounted) return;
    AnxLog.severe('MD5 check failed');
    _showImportDialog(
      supportedFiles,
      [],
      {},
      unsupportedFiles,
      fileList,
      ref,
      folderId,
    );
  }
}

void _showImportDialog(
  List<File> uniqueFiles,
  List<File> duplicateFiles,
  Map<String, Book> duplicateInfo,
  List<File> unsupportedFiles,
  List<File> fileList,
  WidgetRef ref,
  int folderId,
) {
  BuildContext context = navigatorKey.currentContext!;

  Widget bookItem(
    String filePath,
    Widget icon, {
    bool isDuplicate = false,
    String? duplicateTitle,
    String? errorMessage,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(width: 24, height: 24, child: icon),
            Expanded(
              child: Text(
                path.basename(filePath),
                style: TextStyle(
                  fontWeight: FontWeight.w300,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (errorMessage != null)
              IconButton(
                icon: const Icon(Icons.info_outline, size: 16),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                onPressed: () {
                  showDialog(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: Text(L10n.of(context).commonError),
                      content: SelectableText(errorMessage),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: Text(L10n.of(context).commonOk),
                        ),
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
        if (isDuplicate && duplicateTitle != null)
          Padding(
            padding: const EdgeInsets.only(left: 28, top: 2),
            child: Text(
              L10n.of(context).duplicateOf(duplicateTitle),
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),
        if (errorMessage != null)
          Padding(
            padding: const EdgeInsets.only(left: 28, top: 2),
            child: Text(
              'Error: ${errorMessage.length > 50 ? "${errorMessage.substring(0, 50)}..." : errorMessage}',
              style: const TextStyle(fontSize: 12, color: Colors.red),
            ),
          ),
      ],
    );
  }

  bool running = false, aborted = false;
  void stopImport(ImportSession? active) {
    aborted = true;
    active?.cancel();
  }

  ImportSession? pending;
  bool skipDuplicates = true;

  showDialog(
    barrierDismissible: false,
    context: context,
    builder: (BuildContext context) {
      String currentHandlingFile = '';
      List<String> errorFiles = [];
      bool finished = false;
      Map<String, String> errorMessages = {};

      return StatefulBuilder(
        builder: (context, setState) {
          return AlertDialog(
            title: Text(L10n.of(context).importNBooksSelected(fileList.length)),
            contentPadding: const EdgeInsets.all(16),
            content: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    L10n.of(context)
                        .importSupportTypes(allowBookExtensions.join(' / ')),
                  ),

                  const SizedBox(height: 10),

                  // show unique files
                  for (var file in uniqueFiles)
                    file.path == currentHandlingFile
                        ? bookItem(
                            file.path,
                            Container(
                              padding: const EdgeInsets.all(3),
                              width: 20,
                              height: 20,
                              child: const CircularProgressIndicator(),
                            ),
                          )
                        : bookItem(
                            file.path,
                            errorFiles.contains(file.path)
                                ? const Icon(Icons.error)
                                : const Icon(Icons.done),
                            errorMessage: errorFiles.contains(file.path)
                                ? errorMessages[file.path]
                                : null,
                          ),

                  // show unsupported files
                  if (unsupportedFiles.isNotEmpty) ...[
                    Divider(),
                    SizedBox(height: 10),
                    Text(
                      L10n.of(context)
                          .importNBooksNotSupport(unsupportedFiles.length),
                    ),
                  ],
                  for (var file in unsupportedFiles)
                    bookItem(file.path, const Icon(Icons.error)),

                  // show duplicate files
                  if (duplicateFiles.isNotEmpty) ...[
                    Divider(),
                    const SizedBox(height: 10),
                    Text(L10n.of(context).duplicateFile),
                  ],
                  for (var file in duplicateFiles)
                    if (skipDuplicates)
                      bookItem(
                        file.path,
                        const Icon(Icons.double_arrow_rounded),
                        isDuplicate: true,
                        duplicateTitle: duplicateInfo[file.path]?.title,
                      )
                    else
                      file.path == currentHandlingFile
                          ? bookItem(
                              file.path,
                              Container(
                                padding: const EdgeInsets.all(3),
                                width: 20,
                                height: 20,
                                child: const CircularProgressIndicator(),
                              ),
                              isDuplicate: true,
                              duplicateTitle: duplicateInfo[file.path]?.title,
                            )
                          : bookItem(
                              file.path,
                              errorFiles.contains(file.path)
                                  ? const Icon(Icons.error)
                                  : const Icon(Icons.done),
                              isDuplicate: true,
                              duplicateTitle: duplicateInfo[file.path]?.title,
                              errorMessage: errorFiles.contains(file.path)
                                  ? errorMessages[file.path]
                                  : null,
                            ),

                  // select skip duplicates
                  if (duplicateFiles.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Checkbox(
                          value: skipDuplicates,
                          onChanged: (value) {
                            setState(() {
                              skipDuplicates = value ?? true;
                            });
                          },
                        ),
                        Expanded(
                          child: Text(L10n.of(context).skipDuplicateFiles),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  stopImport(pending);
                  Navigator.pop(context);
                },
                child: Text(L10n.of(context).commonCancel),
              ),
              if (uniqueFiles.isNotEmpty ||
                  (duplicateFiles.isNotEmpty && !skipDuplicates))
                TextButton(
                  onPressed: () async {
                    if (running) return;
                    if (finished) {
                      Navigator.of(context).pop('dialog');
                      return;
                    }

                    running = true;
                    List<File> filesToImport = [...uniqueFiles];
                    if (!skipDuplicates) {
                      filesToImport.addAll(duplicateFiles);
                    }

                    for (var file in filesToImport) {
                      if (aborted || !context.mounted) return;
                      AnxToast.show(path.basename(file.path));
                      setState(() {
                        currentHandlingFile = file.path;
                      });
                      try {
                        final session = pending = ImportSession(
                          Server().imports,
                        );
                        await importBook(
                          file,
                          ref,
                          folderId: folderId,
                          session: session,
                        );
                        if (aborted || !context.mounted) return;
                        setState(() {
                          currentHandlingFile = '';
                        });
                      } catch (e) {
                        if (aborted || !context.mounted) return;
                        AnxLog.severe('Book import failed');
                        setState(() {
                          errorFiles.add(file.path);
                          errorMessages[file.path] = e.toString();
                        });
                      }
                    }

                    running = false;
                    pending = null;
                    setState(() {
                      finished = true;
                    });
                    // saveBook schedules only after the individual import commits.
                  },
                  child: Text(
                    finished
                        ? L10n.of(context).commonOk
                        : L10n.of(context).importImportNBooks(
                            uniqueFiles.length +
                                (skipDuplicates ? 0 : duplicateFiles.length) -
                                errorFiles.length,
                          ),
                  ),
                ),
            ],
          );
        },
      );
    },
  ).whenComplete(() => stopImport(pending));
}

Future<void> importBook(
  File file,
  WidgetRef ref, {
  int folderId = 0,
  ImportSession? session,
}) async {
  final request = session ?? ImportSession(Server().imports);
  await ImportSession.withCopy(file, await getAnxTempDir(), (copy, dir) async {
    final digest = await MD5Service.calculateFileMd5(copy.path);
    if (!request.active) return;
    if (digest == null) throw StateError('无法校验选中的原书');
    final source = path.extension(copy.path).toLowerCase() == '.txt'
        ? await convertFromTxt(copy, workspace: dir)
        : copy;
    if (!request.active) return;
    if (!await fillCloudBook(
      await bookDao.database,
      getFileDir(),
      source,
      active: () => request.active,
      onRestored: (path) {
        LibraryFiles.instance.invalidate(path);
        VaultSession.device.schedule(localOnly: true);
      },
    )) {
      await getBookMetadata(
        source,
        md5: digest,
        folderId: folderId,
        session: request,
      );
    }
  });
  if (ref.context.mounted) ref.invalidate(bookListProvider);
}

Future<void> pushToReadingPage(
  WidgetRef ref,
  BuildContext context,
  Book book, {
  String? cfi,
  String? heroTag,
}) async {
  if (book.isDeleted) {
    AnxToast.show(L10n.of(context).bookDeleted);
    return;
  }

  if (EnvVar.enableInAppPurchase) {
    final iapAsync = ref.read(iapProvider);
    final isFeatureAvailable = iapAsync.maybeWhen(
      data: (state) => state.isFeatureAvailable,
      orElse: () => ref.read(iapProvider.notifier).cachedFeatureAvailable(),
    );

    if (!isFeatureAvailable) {
      Navigator.of(context)
          .push(CupertinoPageRoute(builder: (context) => const IAPPage()));
      return;
    }
  }
  final onDisk = await File(book.fileFullPath).exists();
  if (!context.mounted || !ref.context.mounted) return;
  if (!onDisk) {
    final ready = await runBookTransfer(context, book, BookAction.download);
    if (!context.mounted || !ready) return;
  }
  ref.read(aiChatProvider.notifier).clear();
  final initialThemes = await themeDao.selectThemes();
  if (!context.mounted || !ref.context.mounted) return;
  final navigator = Navigator.of(context, rootNavigator: true);
  final routes = ref.read(readerRoutesProvider);
  final previous = ref.read(currentReadingProvider);
  final parentReader = routes.current;
  if (parentReader != null) TtsHandler().detach(parentReader);
  final handle = routes.push(book.id);
  ref
      .read(currentReadingProvider.notifier)
      .start(CurrentReadingState(book: book, cfi: cfi));

  final currentReading = ref.read(currentReadingProvider.notifier);
  final chapterContentBridge = ref.read(chapterContentBridgeProvider.notifier);
  final tocSearch = ref.read(tocSearchProvider.notifier);

  try {
    await navigator.push(
      CupertinoPageRoute<void>(
        builder: (_) => ReaderScope(
          handle: handle,
          child: ReadingPage(
            key: handle.pageKey,
            handle: handle,
            book: book,
            cfi: cfi,
            initialThemes: initialThemes,
            heroTag: heroTag,
          ),
        ),
      ),
    );
  } finally {
    TtsHandler().detach(handle);
    if (routes.pop(handle)) {
      chapterContentBridge.attach(null);
      tocSearch.clear();
      final parent = routes.current;
      if (parent != null && parent.bookId == previous.book?.id) {
        currentReading.start(previous);
        parent.player?.resumeReader();
      } else {
        currentReading.finish();
      }
    }
  }
}

Future<void> resetBookCover(Book book) async {
  try {
    await getBookMetadata(File(book.fileFullPath), book: book);
  } catch (_) {
    AnxLog.warning('Book cover unavailable');
  }
}

Future<void> saveBook(
  File file,
  String title,
  String author,
  String description,
  String? md5,
  String cover, {
  Book? provideBook,
  ImportSession? session,
  int folderId = 0,
}) async {
  final name = const Uuid().v4();
  final relative = 'file/$name${path.extension(file.path).toLowerCase()}';
  final target = File(getBasePath(relative));
  final db = await bookDao.database;
  File? image;
  bool saved = false;
  try {
    if (cover.startsWith('data:image/') && cover.contains(';base64,')) {
      final bytes = base64Decode(cover.split(',').last);
      final ext = cover
          .substring('data:image'.length + 1, cover.indexOf(';'))
          .toLowerCase();
      if (bytes.isNotEmpty && coverFormats.contains('.$ext')) {
        image = await newCoverFile(getCoverDir(), '.$ext');
        await image.storeBytes(bytes);
      }
    }
    final art = image == null
        ? 'cover/$name.png'
        : 'cover/${path.basename(image.path)}';
    if (provideBook != null) {
      if (image == null) return;
      saved =
          await db.update(
            'tb_books',
            {'cover_path': art},
            where: "id=? AND file_path=? AND COALESCE(cover_path,'')=? AND is_deleted=0",
            whereArgs: [
              provideBook.id,
              provideBook.filePath,
              provideBook.coverPath,
            ],
          ) ==
          1;
      if (saved) {
        VaultSession.device.schedule();
        await removeUnusedCover(db, getCoverDir(), provideBook.coverPath);
      }
      return;
    }
    if (session?.cancelled == true) return;
    await file.copyContent(target);
    if (session?.cancelled == true) return;
    saved = await db.transaction((tx) async {
      if (md5 != null) {
        final existing = await tx.query(
          'tb_books',
          columns: ['id'],
          where: 'file_md5=? AND is_deleted=0',
          whereArgs: [md5],
          limit: 1,
        );
        if (existing.isNotEmpty) return false;
      }
      if (folderId != 0 &&
          (await tx.query(
            'tb_groups',
            columns: ['id'],
            where: 'id=? AND is_deleted=0',
            whereArgs: [folderId],
          )).isEmpty) {
        throw StateError('目标文件夹已经不存在');
      }
      final now = DateTime.now();
      final book = Book(
        id: -1,
        title: title == 'Unknown' || title.trim().isEmpty
            ? path.basenameWithoutExtension(file.path)
            : title,
        coverPath: art,
        filePath: relative,
        lastReadPosition: '',
        readingPercentage: 0,
        author: author,
        description: description,
        groupId: folderId,
        isDeleted: false,
        rating: 0,
        md5: md5,
        createTime: now,
        updateTime: now,
      );
      if (session?.cancelled == true) throw StateError('导入已停止');
      final id = await tx.insert('tb_books', book.toMap());
      if (session?.cancelled == true) throw StateError('导入已停止');
      if (id <= 0) throw StateError('写入书架失败');
      return true;
    });
    if (saved) {
      LibraryFiles.instance.invalidate(target.path);
      VaultSession.device.schedule();
    }
    final ctx = navigatorKey.currentContext;
    if (ctx != null && ctx.mounted) {
      AnxToast.show(saved ? L10n.of(ctx).serviceImportSuccess : '该书已在书架中');
    }
  } finally {
    if (!saved) {
      if (await target.exists()) await target.delete();
      if (image != null && await image.exists()) await image.delete();
    }
  }
}

Future<void> getBookMetadata(
  File file, {
  Book? book,
  String? md5,
  WidgetRef? ref,
  int folderId = 0,
  ImportSession? session,
}) async {
  final request = session ?? ImportSession(Server().imports);
  AnxHeadlessWebView? view;
  final metadata = await request.inspect(
    file,
    (key, ready, fail) async {
      final url = generateUrl(
        'http://127.0.0.1:${Server().port}/$key',
        '',
        importing: true,
      );
      view = AnxHeadlessWebView(
        webViewEnvironment: webViewEnvironment,
        initialUrl: url,
        onWebViewCreated: (controller) {
          controller.addJavaScriptHandler(
            handlerName: 'onImportError',
            callback: (_) {
              if (request.active) fail();
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: 'onMetadata',
            callback: (args) {
              if (!request.active) return null;
              final first = args.firstOrNull;
              if (first is Map) {
                ready(Map<String, dynamic>.from(first));
              } else {
                fail();
              }
              return null;
            },
          );
        },
        onLoadError: (_, _, _, _) => fail(),
        onLoadHttpError: (_, _, _, _) => fail(),
      );
      await view!.run();
    },
    () async {
      await view?.dispose();
    },
  );
  if (request.cancelled) return;
  final authors = metadata['author'];
  final author = authors is List
      ? authors
            .map((a) => a is Map ? a['name'] : a)
            .whereType<String>()
            .join(', ')
      : authors?.toString() ?? 'Unknown';
  await saveBook(
    file,
    metadata['title']?.toString() ?? 'Unknown',
    author,
    metadata['description']?.toString() ?? '',
    md5,
    metadata['cover'] as String? ?? '',
    provideBook: book,
    session: request,
    folderId: folderId,
  );
  if (ref != null && ref.context.mounted) ref.invalidate(bookListProvider);
}
