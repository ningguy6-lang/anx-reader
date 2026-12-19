import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:xml/xml.dart';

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
  DavAuthorizationFailure() : super('WebDAV 登录失效，请重新输入应用专用密码。');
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

abstract class HttpStore implements Store {
  final String backendName;
  final HttpClient _http;
  HttpStore(this.backendName, SecurityContext? context)
    : _http = HttpClient(context: context) {
    // Override the application's optional trust-all callback.
    _http.badCertificateCallback = null;
    _http.connectionTimeout = const Duration(seconds: 12);
    _http.autoUncompress = false;
  }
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
      throw authorizationFailure;
    }
    if ([408, 429, 500, 502, 503, 504].contains(res.statusCode)) {
      await res.listen(null).cancel();
      throw VaultRetry('$backendName 暂时不可用 (${res.statusCode})');
    }
    return res;
  }

  Future<(int, Blob)> sendSmall(HttpClientRequest req) async {
    final res = await sendRequest(req);
    final out = BytesBuilder(copy: false);
    await for (final part in res.timeout(const Duration(seconds: 30))) {
      check(out.length + part.length <= 32 * 1024 * 1024);
      out.add(part);
    }
    return (
      res.statusCode,
      (bytes: out.takeBytes(), tag: res.headers.value('etag')),
    );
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
    final req = await requestBook(name, offset, tag);
    final res = await sendRequest(req);
    final code = res.statusCode;
    if ([400, 412, 416, 501].contains(code) && offset > 0) {
      await res.listen(null).cancel();
      return openBook(name, length);
    }
    try {
      final current = res.headers.value('etag');
      final encoding = res.headers.value('content-encoding');
      check(encoding == null || encoding == 'identity', '原书传输编码无效');
      if (code == 206) {
        if (offset == 0 ||
            current != tag ||
            res.headers.value('content-range') !=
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
        body: res.timeout(const Duration(seconds: 30)),
        offset: offset,
        tag: strong(current) ? current : null,
      );
    } catch (_) {
      await res.listen(null).cancel();
      rethrow;
    }
  }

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

class DavStore extends HttpStore {
  final Uri _base;
  final String _auth;
  bool _conditionalCreation = true;
  DavStore(String url, String user, String password, {SecurityContext? context})
    : _base = Uri.parse(url.endsWith('/') ? url : '$url/'),
      _auth = 'Basic ${base64.encode(utf8.encode('$user:$password'))}',
      super('WebDAV', context) {
    check(
      _base.isScheme('https') &&
          _base.host.isNotEmpty &&
          _base.userInfo.isEmpty &&
          !_base.hasQuery &&
          !_base.hasFragment &&
          !user.contains(':'),
      '仅支持无内嵌凭据的 HTTPS WebDAV 目录',
    );
  }

  @override
  StorageAuthorizationFailure get authorizationFailure =>
      DavAuthorizationFailure();

  Future<HttpClientRequest> _open(
    String method,
    String path, {
    String? match,
  }) async {
    check(RegExp(r'^[A-Za-z0-9_/-]+$').hasMatch(path));
    final req = await openRequest(method, _base.resolve(path));
    req.headers.set('Authorization', _auth);
    if (method == 'PUT') {
      if (match != null) check(strong(match));
      if (match != null || _conditionalCreation) {
        req.headers.set(
          match == null ? 'If-None-Match' : 'If-Match',
          match ?? '*',
        );
      }
      req.headers.contentType = ContentType.binary;
    }
    return req;
  }

  Future<(int, Blob)> _request(
    String method,
    String path, {
    List<int>? data,
    String? match,
  }) async {
    final req = await _open(method, path, match: match);
    if (method == 'PROPFIND') {
      req.headers.set('Depth', '1');
      req.headers.contentType = ContentType('application', 'xml');
      data = utf8.encode(
        '<propfind xmlns="DAV:"><prop><getetag/></prop></propfind>',
      );
    }
    if (data != null) {
      req.contentLength = data.length;
      req.add(data);
    }
    return sendSmall(req);
  }

  @override
  Future<HttpClientRequest> requestBook(
    String name,
    int offset,
    String? tag,
  ) async {
    final req = await _open('GET', vaultRoot + name);
    req.headers.set('Accept-Encoding', 'identity');
    if (offset > 0) {
      req.headers.set('Range', 'bytes=$offset-');
      req.headers.set('If-Range', tag!);
    }
    return req;
  }

  @override
  Future<void> putBook(String name, File source) async {
    check(validId.hasMatch(name));
    if (!_conditionalCreation) {
      final found = await sendRequest(await _open('GET', vaultRoot + name));
      await found.listen(null).cancel();
      if (found.statusCode == 200) return; // Caller always checks readback.
      check(found.statusCode == 404, '无法检查云端原书');
    }
    final req = await _open('PUT', vaultRoot + name);
    await sendFile(req, source);
  }

  Future<List<String>> _list(String path) async {
    final (status, body) = await _request('PROPFIND', path);
    check(status == 207, '服务器不支持 WebDAV 目录枚举');
    final xml = utf8.decode(body.bytes);
    check(!xml.contains('<!DOCTYPE'));
    final doc = XmlDocument.parse(xml);
    check(doc.rootElement.name.local == 'multistatus');
    final names = <String>[];
    for (final response in doc.findAllElements('response', namespace: 'DAV:')) {
      final href = response.getElement('href', namespace: 'DAV:')!.innerText;
      final target = _base.resolve(path).resolve(href);
      final prefix = _base.resolve(path).path;
      if (target.path == prefix.substring(0, prefix.length - 1) ||
          target.path == prefix) {
        continue;
      }
      check(target.path.startsWith(prefix));
      names.add(target.path.substring(prefix.length));
    }
    return names;
  }

  @override
  Future<bool> probe() async {
    final dir = 'anx-probe-${token()}/';
    check((await _request('MKCOL', dir)).$1 == 201, '隔离测试目录创建失败');
    final path = '${dir}test';
    final a = randomBytes(32), b = randomBytes(32);
    var cas = false;
    try {
      _conditionalCreation = true;
      var first = await _request('PUT', path, data: a);
      if ([400, 405, 501].contains(first.$1)) {
        // Refusal of If-None-Match is tested only on the random probe.
        _conditionalCreation = false;
        first = await _request('PUT', path, data: a);
      }
      final read = await _request('GET', path);
      check(
        first.$1 == 201 &&
            read.$1 == 200 &&
            same(read.$2.bytes, a) &&
            (await _list(dir)).contains('test'),
      );
      final tag = read.$2.tag;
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
      // Only our own probe objects may be removed.
      await _request('DELETE', path);
      await _request('DELETE', dir);
    }
    check([201, 405].contains((await _request('MKCOL', vaultRoot)).$1));
    return cas;
  }

  @override
  Future<List<String>> branches() async =>
      (await _list(vaultRoot)).where((s) => s.startsWith('branch-')).toList();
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
