import 'dart:io';

import 'package:anx_reader/main.dart';
import 'package:anx_reader/service/local_library/files.dart';
import 'package:anx_reader/utils/get_path/get_temp_dir.dart';
import 'package:anx_reader/widgets/show_loading.dart';
import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

/// Keep a plaintext copy only for the lifetime of an explicitly approved
/// system share operation. Never share an encrypted container as an EPUB/PDF.
Future<void> withShareableFile(
  File source,
  Directory cache,
  Future<void> Function(File) share,
) async {
  if (!source.protectedContent) return share(source);
  final dir = await cache.createTemp('anx-share-');
  try {
    final copy = File(p.join(dir.path, p.basename(source.path)));
    await source.copyContent(copy);
    await share(copy);
  } finally {
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}

Future<void> shareFile({File? file, String? filePath, String? title}) async {
  if (filePath == null && file == null) {
    return;
  }
  final source = filePath == null ? file! : File(filePath);
  final context = navigatorKey.currentContext!;
  if (source.protectedContent) {
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: const Text('分享未加密的副本？'),
        content: const Text('接收方无需主密码就能打开文件。本机书库仍会保留加密的原件。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('分享副本'),
          ),
        ],
      ),
    );
    if (approved != true || !context.mounted) return;
  }
  final box = context.findRenderObject() as RenderBox;
  final origin = box.localToGlobal(Offset.zero) & box.size;
  showLoading();
  try {
    await withShareableFile(
      source,
      source.protectedContent ? await getAnxTempDir() : source.parent,
      (out) async {
        await SharePlus.instance.share(
          ShareParams(
            title: title ?? p.basename(source.path),
            files: [XFile(out.path)],
            sharePositionOrigin: origin,
          ),
        );
      },
    );
  } finally {
    SmartDialog.dismiss();
  }
}
