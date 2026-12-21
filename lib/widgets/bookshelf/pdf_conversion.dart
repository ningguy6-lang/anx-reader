import 'package:anx_reader/service/local_library/files.dart';
import 'dart:async';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/page/settings_page/conversion.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/service/convert_to_epub/pdf/config.dart';
import 'package:anx_reader/service/convert_to_epub/pdf/convert_from_pdf.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/utils/get_path/get_temp_dir.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'vault_book_actions.dart';

Future<bool> confirmConversion(
  BuildContext context,
  ConversionConfig config,
  String title,
  int bytes, {
  DeviceStore store = ConversionConfig.device,
}) async {
  if (!config.ask) return true;
  bool skip = false;
  final size = bytes < 1024 * 1024
      ? '${(bytes / 1024).ceil()} KB'
      : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  final allow = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        scrollable: true,
        title: const Text('上传 PDF 进行转换？'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('《$title》的完整 PDF（$size）将发送至${config.service.label}。'),
            const SizedBox(height: 8),
            SelectableText(
              config.endpoint.toString(),
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: Theme.of(context).colorScheme.primary),
            ),
            const SizedBox(height: 12),
            const Text('转换服务可以读取和保留原文件。此次上传不受保险库加密保护。转换后会新增一本 EPUB，原书和批注保留。'),
            if (config.service == ConversionService.datalab)
              const Text('Datalab 可能按页收费。'),
            const SizedBox(height: 8),
            CheckboxListTile(
              value: skip,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('永久关闭此接口的上传提醒'),
              subtitle: const Text('可在「更多设置 → PDF 转 EPUB」重新开启。'),
              onChanged: (value) => update(() => skip = value ?? false),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('上传并转换'),
          ),
        ],
      ),
    ),
  );
  if (allow != true) return false;
  if (skip) await config.withWarning(false).save(store);
  return true;
}

final _active = <int>{};

Future<bool> convertShelfPdf(
  BuildContext context,
  WidgetRef ref,
  Book selected,
) async {
  if (!_active.add(selected.id)) return false;
  try {
    Prefs().aiPrivacy.require(AiData.bookText, bookKey: selected.privacyKey, extra: AiExtra.pdf);
    final config =
        await ConversionConfig.load() ??
        (context.mounted ? await openConversionSettings(context) : null);
    if (!context.mounted || config == null) return false;
    final book = await bookDao.selectBookById(selected.id);
    if (!context.mounted) return false;
    if (book.isDeleted || book.filePath != selected.filePath) {
      throw const ConversionFailure('书架已更新，请重新选择这本 PDF。');
    }
    if (!await File(book.fileFullPath).exists()) {
      if (!context.mounted ||
          !await runBookTransfer(context, book, BookAction.download)) {
        return false;
      }
    }
    final source = await PdfSource.inspect(book, getFileDir());
    if (!context.mounted ||
        !await confirmConversion(
          context,
          config,
          book.title,
          source.file.displayLengthSync(),
        )) {
      return false;
    }
    if (!context.mounted) return false;
    final created = await _run(context, source, config);
    VaultSession.device.schedule();
    if (context.mounted) ref.invalidate(bookListProvider);
    AnxToast.show(created ? '已将 EPUB 重排版添加到原书所在文件夹' : '书架中已有这本 EPUB');
    return true;
  } on AiPrivacyDenied catch (e) {
    if (context.mounted) AnxToast.show(L10n.of(context).privacyBlocked(e.data));
  } on ConversionFailure catch (e) {
    AnxToast.show(e.message);
  } on DioException catch (e) {
    AnxToast.show(CancelToken.isCancel(e) ? '已取消。已经上传的内容无法撤回。' : '转换服务连接失败。');
  } on FileSystemException {
    AnxToast.show('无法读写书籍文件，请检查可用空间和文件权限。');
  } catch (_) {
    AnxToast.show('转换未完成，请检查本机安全存储和转换服务设置。');
  } finally {
    _active.remove(selected.id);
  }
  return false;
}

typedef _State = ({String text, double? progress, bool canCancel});

Future<bool> _run(
  BuildContext context,
  PdfSource source,
  ConversionConfig config,
) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final signal = CancelToken();
  final status = ValueNotifier<_State>((
    text: '准备上传',
    progress: null,
    canCancel: true,
  ));
  final dialog = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: ValueListenableBuilder<_State>(
        valueListenable: status,
        builder: (_, state, _) => AlertDialog(
          title: Text(state.text),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                source.book.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 8),
              Text(config.endpoint.host),
              const SizedBox(height: 16),
              LinearProgressIndicator(value: state.progress),
              if (state.progress != null)
                Text('${(state.progress! * 100).floor()}%'),
            ],
          ),
          actions: [
            if (state.canCancel)
              TextButton(
                onPressed: () {
                  if (!status.value.canCancel) return;
                  signal.cancel();
                  status.value = (
                    text: '正在取消',
                    progress: null,
                    canCancel: false,
                  );
                },
                child: const Text('取消转换'),
              ),
          ],
        ),
      ),
    ),
  );
  unawaited(
    navigator.push(dialog).then((_) {
      if (status.value.canCancel) signal.cancel();
    }),
  );
  try {
    return await source.convert(
      config: config,
      db: await bookDao.database,
      temp: await getAnxTempDir(),
      covers: getCoverDir(),
      cancel: signal,
      progress: (text, value) {
        if (!signal.isCancelled) {
          status.value = (text: text, progress: value, canCancel: true);
        }
      },
      onCommit: () =>
          status.value = (text: '正在添加到书架', progress: null, canCancel: false),
    );
  } finally {
    if (dialog.isActive) navigator.removeRoute(dialog);
    status.dispose();
  }
}
