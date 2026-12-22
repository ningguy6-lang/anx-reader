import 'package:flutter/material.dart';

Future<bool> confirmWebDavHttp(
  BuildContext context,
  String origin, {
  required bool importing,
}) async {
  if (!context.mounted) return false;
  final accepted = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(importing ? '本次导入使用 HTTP？' : '使用 HTTP 同步？'),
      content: Text(
        importing
            ? '$origin\n\n'
                  'HTTP 不加密网络连接。已加密的文件仍是密文。\n\n'
                  'WebDAV 用户名、应用专用密码和原版书库中未加密的内容可能被他人截获。'
                  '公网建议使用 HTTPS。'
            : '$origin\n\n'
                  '书库数据仍会在本机加密后上传。HTTP 不加密网络连接，'
                  'WebDAV 用户名和应用专用密码可能被截获。公网建议使用 HTTPS。\n\n'
                  '确认后，此账号的手动同步和自动同步都将使用 HTTP。',
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(importing ? '本次使用 HTTP' : '使用 HTTP 同步'),
        ),
      ],
    ),
  );
  return context.mounted && accepted == true;
}
