import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:flutter/material.dart';

enum _Removal { verify, once, always }

Future<BookAction?> confirmLocalRemoval(
  BuildContext context,
  String title,
) async {
  final prefs = Prefs();
  final ask = prefs.askBeforeRemovingLocalBook;
  final choice = await showDialog<_Removal>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('仅删除本地文件？'),
      content: Text(
        '《$title》的书架记录、笔记、进度和云端文件都会保留。下次打开时会重新下载。\n\n'
        '${ask ? '核验会读取整本云端密文并检查完整性，可能消耗较多流量。' : '已关闭云端核验，可在同步设置中重新开启。'}'
        '跳过核验时，如果云端副本已丢失或损坏，可能无法恢复原书。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        if (ask)
          TextButton(
            onPressed: () => Navigator.pop(context, _Removal.always),
            child: const Text('以后都不核验并删除'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context, _Removal.once),
          child: Text(ask ? '本次跳过核验并删除' : '仅删除本地文件'),
        ),
        if (ask)
          FilledButton(
            onPressed: () => Navigator.pop(context, _Removal.verify),
            child: const Text('核验后删除'),
          ),
      ],
    ),
  );
  if (choice == null) return null;
  if (choice == _Removal.always) {
    await prefs.setAskBeforeRemovingLocalBook(false);
  }
  return choice == _Removal.verify
      ? BookAction.removeVerified
      : BookAction.removeOffline;
}

Future<bool> runBookTransfer(
  BuildContext context,
  Book book,
  BookAction action,
) async {
  final session = VaultSession.device;
  final navigator = Navigator.of(context, rootNavigator: true);
  final progress = ValueNotifier<double?>(null);
  final download = action == BookAction.download;
  var cancelled = false;
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(switch (action) {
          BookAction.download => '正在下载原书',
          BookAction.removeVerified => '正在核验云端副本',
          BookAction.removeOffline => '正在删除本地文件',
        }),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 16),
            ValueListenableBuilder<double?>(
              valueListenable: progress,
              builder: (_, value, _) => Column(
                children: [
                  LinearProgressIndicator(value: value),
                  if (value != null)
                    Text(value == 1 ? '正在校验…' : '${(value * 100).floor()}%'),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (download)
            TextButton(
              onPressed: () {
                cancelled = true;
                session.cancelBookTransfer();
              },
              child: const Text('暂停下载'),
            ),
        ],
      ),
    ),
  );
  unawaited(navigator.push(route));
  try {
    await session.transferBook(
      book,
      action,
      progress: (done, size) {
        if (cancelled) throw VaultFailure('下载已暂停');
        progress.value = done / size;
      },
    );
    if (!download) AnxToast.show('已删除本地原书，书架和云端文件已保留');
    return true;
  } catch (e) {
    AnxToast.show(
      cancelled
          ? '下载已暂停，再次打开可继续'
          : e is VaultFailure
          ? e.reason
          : download
          ? '下载未完成，请检查网络和可用空间后重新打开'
          : '未能删除本地文件，请重试',
    );
    return false;
  } finally {
    if (route.isActive) navigator.removeRoute(route);
    progress.dispose();
  }
}
