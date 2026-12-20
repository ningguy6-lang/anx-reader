import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../sync/webdav_connection.dart';
import 'diagnostics.dart';

final _random = Random.secure();
Uint8List randomBytes(int n) =>
    Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));
String token() => base64Url.encode(randomBytes(18));
final validId = RegExp(r'^[A-Za-z0-9_-]{24}$');
bool strong(String? tag) => tag != null && RegExp(r'^"[!#-~]*"$').hasMatch(tag);
void check(bool ok, [String reason = '校验失败，未确认本次同步']) {
  if (!ok) throw VaultFailure(reason);
}

class VaultFailure implements Exception {
  final String reason;
  VaultFailure(this.reason);
}

class VaultRetry extends VaultFailure {
  VaultRetry(super.reason);
}

void checkStable(bool stable, String reason) {
  if (!stable) throw VaultRetry(reason);
}

class VaultHistoryFailure extends VaultFailure {
  VaultHistoryFailure(super.reason);
}

class InvalidBookRange extends VaultFailure {
  InvalidBookRange() : super('续传位置或版本不一致，重新打开将从头下载');
}

class StorageAuthorizationFailure extends VaultFailure {
  StorageAuthorizationFailure(super.reason);
}

class DavAuthorizationFailure extends StorageAuthorizationFailure {
  DavAuthorizationFailure([int code = 401])
    : super(
        code == 403
            ? 'WebDAV 拒绝访问 (403)，请检查挂载目录和应用密码的读写权限。'
            : 'WebDAV 登录失败 (401)，请核对用户名和应用专用密码。',
      );
}

typedef BookResponse = ({Stream<List<int>> body, String? tag, int offset});
typedef Blob = ({List<int> bytes, String? tag});

abstract interface class Store {
  Future<bool> probe();
  Future<void> putBook(String name, File source);
  Future<BookResponse> openBook(
    String name,
    int length, {
    int offset = 0,
    String? tag,
  });
  Future<List<String>> branches();
  Future<Blob?> get(String name);
  Future<bool> put(String name, List<int> bytes, {String? match});
}

const vaultRoot = 'anx-vault-v1/';

/// A confirmed append-only vault can keep publishing random objects without
/// retesting a server's ability to replace a shared directory pointer.
abstract interface class ImmutableWrites implements Store {
  void useImmutableWrites();
}

abstract class HttpStore implements Store {
  void close();
  Future<HttpPayload> fetchBook(String name, int offset, String? tag);

  Future<(int, Blob)> readSmall(HttpPayload res) async {
    final out = BytesBuilder(copy: false);
    await for (final part in res.body.timeout(const Duration(seconds: 30))) {
      check(
        out.length + part.length <= 32 * 1024 * 1024,
        '云端目录响应超过 32 MB，已停止处理',
      );
      out.add(part);
    }
    return (res.statusCode, (bytes: out.takeBytes(), tag: res.header('etag')));
  }

  // Metadata still has a strict size cap. Book bodies never pass through
  // BytesBuilder and are consumed with backpressure by the frame decoder.
  @override
  Future<BookResponse> openBook(
    String name,
    int length, {
    int offset = 0,
    String? tag,
  }) async {
    check(validId.hasMatch(name) && offset >= 0 && offset < length);
    if (offset > 0) check(strong(tag));
    final res = await fetchBook(name, offset, tag);
    final code = res.statusCode;
    if ([400, 412, 416, 501].contains(code) && offset > 0) {
      await res.body.listen(null).cancel();
      return openBook(name, length);
    }
    try {
      final current = res.header('etag');
      final encoding = res.header('content-encoding');
      check(encoding == null || encoding == 'identity', '原书传输编码无效');
      if (code == 206) {
        if (offset == 0 ||
            current != tag ||
            res.header('content-range') !=
                'bytes $offset-${length - 1}/$length' ||
            (res.contentLength >= 0 && res.contentLength != length - offset)) {
          throw InvalidBookRange();
        }
      } else {
        check(code == 200, '无法读取云端原书 ($code)');
        offset = 0; // Server ignored Range or the validator changed.
      }
      check(
        res.contentLength == -1 || res.contentLength == length - offset,
        '云端原书大小不符',
      );
      return (
        body: res.body.timeout(const Duration(seconds: 30)),
        offset: offset,
        tag: strong(current) ? current : null,
      );
    } catch (_) {
      await res.body.listen(null).cancel();
      rethrow;
    }
  }
}

abstract class ObjectHttpStore extends HttpStore {
  final String backendName;
  final HttpClient _http;
  ObjectHttpStore(this.backendName, SecurityContext? context)
    : _http = HttpClient(context: context) {
    // Override the application's optional trust-all callback.
    _http.badCertificateCallback = null;
    _http.connectionTimeout = const Duration(seconds: 12);
    _http.autoUncompress = false;
  }
  @override
  void close() => _http.close(force: true);

  StorageAuthorizationFailure get authorizationFailure;
  Future<HttpClientRequest> requestBook(String name, int offset, String? tag);

  Future<HttpClientRequest> openRequest(String method, Uri uri) async {
    final req = await _http
        .openUrl(method, uri)
        .timeout(const Duration(seconds: 20));
    req.followRedirects = false;
    req.headers.set('Cache-Control', 'no-cache, no-store');
    return req;
  }

  Future<HttpClientResponse> sendRequest(HttpClientRequest req) async {
    final res = await req.close().timeout(const Duration(seconds: 40));
    if (res.statusCode == 401 || res.statusCode == 403) {
      await res.listen(null).cancel();
      SyncDiagnostics.record(SyncStage.auth, res.statusCode);
      throw authorizationFailure;
    }
    if ([408, 429, 500, 502, 503, 504].contains(res.statusCode)) {
      await res.listen(null).cancel();
      throw VaultRetry('$backendName 暂时不可用 (${res.statusCode})');
    }
    return res;
  }

  Future<HttpPayload> _stream(HttpClientRequest req) async {
    final res = await sendRequest(req);
    return (
      statusCode: res.statusCode,
      body: res,
      header: res.headers.value,
      contentLength: res.contentLength,
    );
  }

  @override
  Future<HttpPayload> fetchBook(String name, int offset, String? tag) async =>
      _stream(await requestBook(name, offset, tag));

  Future<(int, Blob)> sendSmall(HttpClientRequest req) async =>
      readSmall(await _stream(req));

  Future<void> sendFile(HttpClientRequest req, File source) async {
    req.contentLength = await source.length();
    Timer? idle;
    void reset() {
      idle?.cancel();
      idle = Timer(const Duration(seconds: 60), () {
        req.abort(TimeoutException('上传超时'));
      });
    }

    reset();
    try {
      await req.addStream(
        source.openRead().map((chunk) {
          reset();
          return chunk;
        }),
      );
      final res = await sendRequest(req);
      await res.drain<void>().timeout(const Duration(seconds: 30));
      check(
        [200, 201, 204, 412].contains(res.statusCode),
        '原书上传失败 (${res.statusCode})',
      );
    } catch (_) {
      req.abort();
      rethrow;
    } finally {
      idle?.cancel();
    }
  }
}

class DavStore extends HttpStore implements ImmutableWrites {
  final Uri _base;
  late final WebDavConnection _client;
  bool _conditionalCreation = true;
  bool _rootKnown = false;
  DavStore(String url, String user, String password, {SecurityContext? context})
    : _base = _address(url) {
    check(
      _base.isScheme('https') &&
          _base.host.isNotEmpty &&
          _base.userInfo.isEmpty &&
          !_base.hasQuery &&
          !_base.hasFragment &&
          !user.contains(':'),
      '仅支持无内嵌凭据的 HTTPS WebDAV 目录',
    );
    check(
      _base.host != 'dav.jianguoyun.com' || _base.path.startsWith('/dav/'),
      '坚果云地址请填 $nutstoreRoot 或该地址下已有的可写目录',
    );
    _client = WebDavConnection(_base, user, password, context: context);
  }

  static Uri _address(String url) {
    final address = normalizeDavAddress(url);
    return Uri.parse(address.endsWith('/') ? address : '$address/');
  }

  @override
  void close() => _client.close();

  @override
  void useImmutableWrites() => _conditionalCreation = false;

  Future<HttpPayload> _send(
    String method,
    String path, {
    List<int>? data,
    File? file,
    String? match,
    int offset = 0,
    String? rangeTag,
    int depth = 1,
  }) async {
    check(RegExp(r'^[A-Za-z0-9_/-]+$').hasMatch(path));
    final probe = path.contains('/anx-probe-');
    final step = switch (method) {
      'MKCOL' => probe ? SyncStage.probeCreate : SyncStage.createRoot,
      'DELETE' => SyncStage.probeCleanup,
      'PROPFIND' => probe ? SyncStage.probeList : SyncStage.listRoot,
      'PUT' =>
        probe
            ? SyncStage.probePut
            : path.endsWith('/head')
            ? SyncStage.writeHead
            : path.contains('/branch-')
            ? SyncStage.writeBranch
            : SyncStage.putObject,
      _ =>
        probe
            ? SyncStage.probeRead
            : path.endsWith('/head')
            ? SyncStage.readHead
            : path.contains('/branch-')
            ? SyncStage.readBranch
            : SyncStage.getObject,
    };

    final headers = <String, String>{};
    if (method == 'PROPFIND') {
      headers.addAll({
        'depth': '$depth',
        'content-type': 'application/xml;charset=UTF-8',
        'accept': 'application/xml,text/xml',
      });
      data = utf8.encode(
        '<propfind xmlns="DAV:"><prop><resourcetype/><getetag/></prop></propfind>',
      );
    }
    if (method == 'PUT') {
      if (match != null) check(strong(match));
      if (match != null || _conditionalCreation) {
        headers[match == null ? 'if-none-match' : 'if-match'] = match ?? '*';
      }
    }
    if (offset > 0) {
      headers['range'] = 'bytes=$offset-';
      headers['if-range'] = rangeTag!;
    }
    final HttpPayload res;
    try {
      res = await _client.request(
        method,
        path,
        headers: headers,
        bytes: data,
        file: file,
        onResponse: (code, redirected) => SyncDiagnostics.record(
          redirected ? SyncStage.redirect : step,
          code,
        ),
      );
    } on DavRedirectError catch (e) {
      if (e.temporary) throw VaultRetry(e.message);
      throw VaultFailure(e.message);
    }
    final status = res.statusCode;
    if (status == 401 || status == 403) {
      await res.body.listen(null).cancel();
      SyncDiagnostics.record(SyncStage.auth, status);
      throw DavAuthorizationFailure(status);
    }
    if (const [408, 429, 500, 502, 503, 504].contains(status)) {
      await res.body.listen(null).cancel();
      throw VaultRetry('WebDAV 暂时不可用 ($status)');
    }
    return res;
  }

  Future<(int, Blob)> _request(
    String method,
    String path, {
    List<int>? data,
    String? match,
    int depth = 1,
  }) async => readSmall(
    await _send(method, path, data: data, match: match, depth: depth),
  );

  @override
  Future<HttpPayload> fetchBook(String name, int offset, String? tag) =>
      _send('GET', vaultRoot + name, offset: offset, rangeTag: tag);

  @override
  Future<void> putBook(String name, File source) async {
    check(validId.hasMatch(name));
    if (!_conditionalCreation) {
      final found = await _send('GET', vaultRoot + name);
      await found.body.listen(null).cancel();
      if (found.statusCode == 200) {
        return; // BookTransfer verifies the encrypted bytes.
      }
      check(found.statusCode == 404, '无法检查云端原书 (${found.statusCode})');
    }
    final response = await _send('PUT', vaultRoot + name, file: source);
    await response.body.drain<void>().timeout(const Duration(seconds: 30));
    check(
      [200, 201, 204, 412].contains(response.statusCode),
      '原书上传失败 (${response.statusCode})',
    );
  }

  Future<({bool self, List<String> names})> _listing(
    String path, {
    bool checkOnly = false,
  }) async {
    final (status, body) = await _request(
      'PROPFIND',
      path,
      depth: checkOnly ? 0 : 1,
    );
    if (checkOnly && const [400, 404, 405, 409].contains(status)) {
      return (self: false, names: <String>[]);
    }
    check(status == 207, 'WebDAV 无法列出目录 (PROPFIND $status)，请核对挂载地址和目录权限');
    try {
      return _directoryEntries(path, body);
    } catch (_) {
      SyncDiagnostics.record(SyncStage.invalidListing, status);
      rethrow;
    }
  }

  ({bool self, List<String> names}) _directoryEntries(String path, Blob body) {
    final xml = utf8.decode(body.bytes);
    check(!xml.contains('<!DOCTYPE'), 'WebDAV 目录响应包含不支持的 XML 声明');
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xml);
    } catch (_) {
      throw VaultFailure('WebDAV 返回的目录不是有效的 XML');
    }
    check(
      doc.rootElement.name.local == 'multistatus',
      'WebDAV 目录缺少 multistatus 响应',
    );
    final names = <String>{};
    var self = false;
    final dir = path.split('/').where((s) => s.isNotEmpty).last;
    // Accept absolute URLs, mount-relative paths (without /webdav) and
    // direct child names. Never use server-provided hrefs as request URLs.
    for (final response in doc.rootElement.childElements.where(
      (e) => e.name.local == 'response',
    )) {
      final href = response.childElements
          .where((e) => e.name.local == 'href')
          .firstOrNull
          ?.innerText
          .trim();
      check(href != null && href.isNotEmpty, 'WebDAV 目录条目缺少 href');
      final uri = Uri.tryParse(href!);
      check(uri != null, 'WebDAV 返回了无效目录路径');
      final segments = uri!.pathSegments
          .expand((s) => s.split('/'))
          .where((s) => s.isNotEmpty && s != '.')
          .toList();
      if (segments.isEmpty) continue;
      final statuses = response.descendantElements.where(
        (e) => e.name.local == 'status',
      );
      bool success(XmlElement e) =>
          RegExp(r'^HTTP/\S+\s+2\d\d\b').hasMatch(e.innerText.trim());
      check(
        statuses.isEmpty || statuses.any(success),
        'WebDAV 返回了不可读取的目录条目，请检查目录权限',
      );
      if (segments.last == dir) {
        final types = response.descendantElements.where(
          (e) => e.name.local == 'resourcetype',
        );
        check(
          types.isEmpty ||
              types.any(
                (type) =>
                    type.childElements.any((e) => e.name.local == 'collection'),
              ),
          'WebDAV 保险库路径已被同名文件占用，请换用可写目录',
        );
        self = true;
        continue;
      }
      check(
        !segments.contains('..') &&
            (segments.length == 1 || segments[segments.length - 2] == dir),
        'WebDAV 返回的目录与实际挂载路径不一致，请检查 WebDAV 地址',
      );
      names.add(segments.last);
    }
    return (self: self, names: names.toList());
  }

  Future<void> _ensureRoot() async {
    if (_rootKnown) return;
    final code = await _client.ensureCollection(
      vaultRoot,
      exists: (path) async => (await _listing(path, checkOnly: true)).self,
      create: (path) async => (await _request('MKCOL', path)).$1,
    );
    final hint = _base.host == 'dav.jianguoyun.com'
        ? '请使用 $nutstoreRoot 或其下已有的可写目录，并核对应用专用密码'
        : '请确认 WebDAV 挂载地址和目录写入权限';
    check(
      code == null || const [200, 201, 204].contains(code),
      'WebDAV 无法创建保险库目录 (MKCOL $code)，$hint',
    );
    _rootKnown = true;
  }

  Future<Blob> _probeRead(String path, List<int> expected) async {
    for (var attempt = 0; ; attempt++) {
      final (code, blob) = await _request('GET', path);
      if (code == 200 && same(blob.bytes, expected)) return blob;
      if (attempt >= 2 || ![200, 404].contains(code)) {
        SyncDiagnostics.record(SyncStage.readMismatch, code);
        throw VaultRetry(
          code == 200
              ? 'WebDAV 测试文件读回内容不一致，未写入书库。'
              : 'WebDAV 测试文件写入后无法读回 (GET $code)，请检查下载权限',
        );
      }
      await Future<void>.delayed(Duration(milliseconds: 350 * (attempt + 1)));
    }
  }

  @override
  Future<bool> probe() async {
    SyncDiagnostics.record(SyncStage.probe);
    await _ensureRoot();
    // The app's private collection is the isolation boundary. Probe keys
    // cannot be mistaken for a book, branch, or head. Never remove a folder.
    final name = 'anx-probe-${token()}';
    final path = vaultRoot + name;
    final a = randomBytes(32), b = randomBytes(32);
    var cas = false;
    var created = false;
    try {
      Future<void> requireAbsent() async {
        final response = await _send('GET', path);
        await response.body.listen(null).cancel();
        check(
          response.statusCode == 404,
          'WebDAV 无法确认测试文件路径为空 (GET ${response.statusCode})',
        );
      }

      await requireAbsent();
      _conditionalCreation = true;
      var first = await _request('PUT', path, data: a);
      if ([400, 405, 501].contains(first.$1)) {
        await requireAbsent();
        _conditionalCreation = false;
        first = await _request('PUT', path, data: a);
      }
      check(
        [200, 201, 204].contains(first.$1),
        'WebDAV 测试文件上传失败 (PUT ${first.$1})，请检查挂载写入权限和配额',
      );
      final read = await _probeRead(path, a);
      created = true;
      for (
        var attempt = 0;
        !(await _listing(vaultRoot)).names.contains(name);
        attempt++
      ) {
        if (attempt >= 2) {
          SyncDiagnostics.record(SyncStage.missingEntry);
          throw VaultRetry('测试文件可读，但 WebDAV 目录未列出新文件。请稍后重新同步。');
        }
        await Future<void>.delayed(Duration(milliseconds: 350 * (attempt + 1)));
      }
      SyncDiagnostics.record(SyncStage.probeCondition);
      final tag = read.tag;
      _conditionalCreation =
          _conditionalCreation &&
          (await _request('PUT', path, data: b)).$1 == 412;
      if (_conditionalCreation &&
          strong(tag) &&
          (await _request('PUT', path, data: b, match: '"${token()}"')).$1 ==
              412 &&
          same((await _request('GET', path)).$2.bytes, a) &&
          [
            200,
            201,
            204,
          ].contains((await _request('PUT', path, data: b, match: tag)).$1)) {
        final after = await _request('GET', path);
        cas =
            after.$1 == 200 &&
            strong(after.$2.tag) &&
            after.$2.tag != tag &&
            same(after.$2.bytes, b) &&
            (await _request('PUT', path, data: a, match: tag)).$1 == 412 &&
            same((await _request('GET', path)).$2.bytes, b);
      }
    } finally {
      if (created) {
        try {
          await _request('DELETE', path);
        } catch (_) {
          // A cleanup failure must not hide a failed write or readback.
          SyncDiagnostics.record(SyncStage.probeCleanup);
        }
      }
    }
    return cas;
  }

  @override
  Future<List<String>> branches() async {
    final directory = await _listing(vaultRoot);
    _rootKnown = directory.self || directory.names.isNotEmpty;
    return directory.names.where((s) => s.startsWith('branch-')).toList();
  }

  @override
  Future<Blob?> get(String name) async {
    final (code, blob) = await _request('GET', vaultRoot + name);
    if (code == 404) return null;
    check(code == 200, '远端读取失败 ($code)');
    return blob;
  }

  @override
  Future<bool> put(String name, List<int> bytes, {String? match}) async {
    check(match == null || name == 'head');
    check(name != 'head' || _conditionalCreation);
    if (!_conditionalCreation) {
      check(
        validId.hasMatch(name) ||
            (name.startsWith('branch-') && validId.hasMatch(name.substring(7))),
      );
      check(await get(name) == null, '随机对象名已存在');
    }
    final (code, _) = await _request(
      'PUT',
      vaultRoot + name,
      data: bytes,
      match: match,
    );
    if (code == 412) return false;
    check([200, 201, 204].contains(code), '远端写入失败 ($code)');
    return true;
  }
}

bool same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
