import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../book_cover.dart';
import '../local_library/files.dart';
import '../sync/webdav_connection.dart';
import '../vault/library.dart';
import '../vault/transport.dart';

final _databaseName = RegExp(r'^database(\d{0,9})\.db$');
const _mib = 1024 * 1024;

/// The only remote paths accepted from the old database are direct children
/// of two fixed directories. Never resolve a DB path or a DAV href as a URL.
String? legacyAsset(Object? value, {required bool cover}) {
  if (value is! String) return null;
  final folder = cover ? 'cover' : 'file';
  const oldPrefix = '/data/user/0/com.anxcye.anx_reader/app_flutter/';
  var path = value.replaceAll('\\', '/');
  if (path.startsWith(oldPrefix)) path = path.substring(oldPrefix.length);
  final name = p.posix.basename(path);
  if (path != '$folder/$name' ||
      name.isEmpty ||
      name.length > 512 ||
      RegExp(r'[\x00-\x1f\x7f:]|%[a-fA-F0-9]{2}').hasMatch(name)) {
    return null;
  }
  final extension = p.posix.extension(name).toLowerCase();
  final allowed = cover ? {...coverFormats, '.octet-stream'} : bookFormats;
  return allowed.contains(extension) ? path : null;
}

/// A one-way source. Intentionally offers no probe, write or delete API.
class LegacyWebDav {
  LegacyWebDav._(WebDavConnection dav, [this._authorized])
    : _dav = dav,
      _prefix = dav.base.path.endsWith('/anx/') ? '' : 'anx/';

  WebDavConnection? _dav;
  final bool Function()? _authorized;
  final String _prefix;
  bool get closed => _dav == null || _authorized?.call() == false;

  /// A saved account must never send its credentials over HTTP.
  factory LegacyWebDav(
    String address,
    String user,
    String password, {
    SecurityContext? context,
    bool Function()? authorized,
  }) {
    final root = _validatedRoot(address, user, password);
    check(root.isScheme('https'), '使用当前 WebDAV 连接时需要 HTTPS 地址');
    return LegacyWebDav._(
      WebDavConnection(root, user, password, context: context),
      authorized,
    );
  }

  /// Only an explicitly confirmed, one-time import may use HTTP.
  static Future<LegacyWebDav?> openTemporary(
    String address,
    String user,
    String password, {
    required Future<bool?> Function(String origin) confirmHttp,
  }) async {
    final root = _validatedRoot(address, user, password);
    if (root.isScheme('http') && await confirmHttp(root.origin) != true) {
      return null;
    }
    return LegacyWebDav._(WebDavConnection(root, user, password));
  }

  static Uri _validatedRoot(String address, String user, String password) {
    final url = normalizeDavAddress(address);
    final uri = Uri.tryParse(url);
    check(
      uri != null &&
          (uri.isScheme('https') || uri.isScheme('http')) &&
          uri.host.isNotEmpty &&
          !uri.hasQuery &&
          !uri.hasFragment &&
          uri.userInfo.isEmpty &&
          user.trim().isNotEmpty &&
          !user.contains(':') &&
          password.isNotEmpty,
      '请填写原版 WebDAV 地址（https:// 或 http://）、用户名和应用专用密码',
    );
    final root = Uri.parse(url.endsWith('/') ? url : '$url/');
    check(
      root.host != 'dav.jianguoyun.com' || root.path.startsWith('/dav/'),
      '坚果云地址请填 $nutstoreRoot 或该地址下的原版目录',
    );
    return root;
  }

  void close() {
    _dav?.close();
    _dav = null;
  }

  Future<HttpPayload> _read(String path, {bool listing = false}) async {
    check(!closed, '导入连接已关闭，请重新读取原版书架');
    final HttpPayload response;
    try {
      response = await _dav!.request(
        listing ? 'PROPFIND' : 'GET',
        '$_prefix$path',
        onResponse: (_, _) {},
        headers: listing
            ? const {
                'depth': '1',
                'content-type': 'application/xml;charset=UTF-8',
                'accept': 'application/xml,text/xml',
              }
            : const {},
        bytes: listing
            ? utf8.encode(
                '<propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>',
              )
            : null,
      );
    } on DavRedirectError catch (e) {
      throw VaultFailure(e.message);
    }
    final code = response.statusCode;
    if (code != (listing ? 207 : 200)) {
      await response.body.listen(null).cancel();
      if (code == 401 || code == 403) throw DavAuthorizationFailure(code);
      if (!listing && code == 404) return response;
      if (listing && code == 404) {
        throw VaultFailure('找不到原版 anx 目录，请核对 WebDAV 地址。');
      }
      if (code == 429) throw VaultRetry('旧网盘请求过于频繁，请稍后再试。');
      throw VaultFailure('读取原版${listing ? "目录" : "文件"}失败（HTTP $code）');
    }
    return response;
  }

  Future<List<String>> databases() async {
    final response = await _read('', listing: true);
    final bytes = BytesBuilder(copy: false);
    await for (final part in response.body.timeout(
      const Duration(seconds: 30),
    )) {
      check(bytes.length + part.length <= 8 * _mib, '原版目录响应过大');
      bytes.add(part);
    }
    final names = <String>{};
    try {
      final xml = utf8.decode(bytes.takeBytes());
      check(!xml.contains('<!DOCTYPE'), '不支持该 WebDAV 目录格式');
      final root = XmlDocument.parse(xml).rootElement;
      check(root.name.local == 'multistatus', '无法识别 WebDAV 目录');
      for (final item in root.childElements.where(
        (e) => e.name.local == 'response',
      )) {
        final href = item.childElements
            .where((e) => e.name.local == 'href')
            .firstOrNull
            ?.innerText
            .trim();
        final parts = href == null ? null : Uri.tryParse(href)?.pathSegments;
        if (parts == null ||
            parts.isEmpty ||
            (parts.length > 1 && parts[parts.length - 2] != 'anx')) {
          continue;
        }
        if (_databaseName.hasMatch(parts.last)) names.add(parts.last);
      }
    } on VaultFailure {
      rethrow;
    } catch (_) {
      throw VaultFailure('原版 WebDAV 目录格式异常，请检查挂载地址');
    }
    check(names.isNotEmpty, 'anx 目录下未找到原版的 database*.db 书库。');
    int version(String name) =>
        int.tryParse(_databaseName.firstMatch(name)![1]!) ?? 0;
    return names.toList()..sort((a, b) => version(b).compareTo(version(a)));
  }

  Future<void> database(String name, File target) async {
    check(_databaseName.hasMatch(name), '无效的书库文件名');
    check(await _download(name, target, 128 * _mib), '原版数据库不存在或为空，请重新读取。');
    final header = await target.open();
    try {
      check(
        same(await header.read(16), ascii.encode('SQLite format 3\x00')),
        '原版数据库格式不受支持，请选择其他版本。',
      );
    } finally {
      await header.close();
    }
  }

  Future<bool> asset(String relative, File target, {required bool cover}) {
    check(legacyAsset(relative, cover: cover) == relative, '原版书库的文件路径无效');
    final path = relative.split('/').map(Uri.encodeComponent).join('/');
    return _download('data/$path', target, cover ? 32 * _mib : null);
  }

  Future<bool> _download(String path, File target, int? limit) async {
    final res = await _read(path);
    if (res.statusCode == 404) return false;
    final type = res.header('content-type')?.toLowerCase();
    if ((limit != null && res.contentLength > limit) ||
        type?.startsWith('text/html') == true ||
        ![null, 'identity'].contains(res.header('content-encoding'))) {
      await res.body.listen(null).cancel();
      throw VaultFailure('原版文件过大或服务返回了异常内容，未导入。');
    }
    var size = 0;
    final data = res.body.timeout(const Duration(seconds: 40)).map((chunk) {
      check(!closed, '导入连接已关闭，请重新读取原版书架');
      size += chunk.length;
      check(limit == null || size <= limit, '原版文件超过大小上限');
      return chunk;
    });
    await target.storeStream(data, length: res.contentLength);
    check(res.contentLength < 0 || size == res.contentLength, '下载中断，请重试。');
    return size > 0;
  }
}
