import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:webdav_client/webdav_client.dart' as dav;

/// Keep the original reader's client and header defaults. The streaming
/// interface below leaves status codes and validators available to the caller.
dav.Client createDavClient(String url, String user, String password) =>
    dav.newClient(url, user: user, password: password, debug: false)
      ..setHeaders({
        'accept-charset': 'utf-8',
        'content-type': 'application/octet-stream',
      })
      ..setConnectTimeout(8000);

const nutstoreRoot = 'https://dav.jianguoyun.com/dav/';

typedef ConfirmWebDavHttp = Future<bool?> Function(String origin);

String normalizeDavAddress(String input) {
  final raw = input.trim();
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      !(uri.isScheme('https') || uri.isScheme('http')) ||
      uri.host != 'dav.jianguoyun.com' ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.userInfo.isNotEmpty) {
    return raw;
  }
  final path = uri.path.replaceAll(RegExp('/+'), '/');
  if (path.isEmpty || path == '/' || path == '/dav') {
    return uri.replace(path: '/dav/').toString();
  }
  return path == uri.path ? raw : uri.replace(path: path).toString();
}

/// Parse the same directory for the confirmation prompt and the DAV client.
Uri? webDavDirectory(String input) {
  final address = normalizeDavAddress(input);
  final root = Uri.tryParse(address.endsWith('/') ? address : '$address/');
  if (root == null ||
      !(root.isScheme('https') || root.isScheme('http')) ||
      root.host.isEmpty ||
      root.userInfo.isNotEmpty ||
      root.hasQuery ||
      root.hasFragment ||
      root.port < 1 ||
      root.port > 65535) {
    return null;
  }
  return root;
}

typedef HttpPayload = ({
  int statusCode,
  Stream<List<int>> body,
  int contentLength,
  String? Function(String name) header,
});

class DavRedirectError implements Exception {
  const DavRedirectError(this.message, {this.temporary = false});
  final String message;
  final bool temporary;
}

/// Transport only. Files are sent verbatim, with no implicit mkdir, delete,
/// credential challenge replay or buffering of the entire request body.
class WebDavConnection {
  WebDavConnection(
    this.base,
    String user,
    String password, {
    SecurityContext? context,
  }) : client = createDavClient(base.toString(), user, password) {
    client.auth = dav.BasicAuth(user: user, pwd: password);
    client.c.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient(context: context)
        ..badCertificateCallback = null
        ..autoUncompress = false,
    );
    client.setConnectTimeout(12000);
    client.setReceiveTimeout(40000);
  }
  final Uri base;
  final dav.Client client;
  void close() => client.c.close(force: true);

  /// Only try the two spellings of the same collection. Some DAV mounts
  /// reject the trailing slash used by Client.mkdir, even on a new folder.
  /// A 400 or 405 alone is never evidence that the collection exists.
  Future<int?> ensureCollection(
    String path, {
    required Future<bool> Function(String path) exists,
    required Future<int> Function(String path) create,
  }) async {
    assert(path.endsWith('/'));
    if (await exists(path)) return null;
    final bare = path.substring(0, path.length - 1);
    var code = await create(path);
    if (const [400, 405, 409, 301, 307, 308].contains(code)) {
      if (await exists(path)) return null;
      code = await create(bare);
      if (const [400, 405, 409].contains(code) && await exists(path)) {
        return null;
      }
    }
    return code;
  }

  Future<HttpPayload> request(
    String method,
    String path, {
    Map<String, String> headers = const {},
    List<int>? bytes,
    File? file,
    required void Function(int code, bool redirected) onResponse,
  }) async {
    final token = CancelToken();
    Timer? idle;
    void resetIdle() {
      idle?.cancel();
      idle = Timer(
        const Duration(seconds: 60),
        () => token.cancel('Upload timed out'),
      );
    }

    final fields = <String, dynamic>{
      'cache-control': 'no-cache, no-store',
      'accept-encoding': 'identity',
      if (method == 'DELETE' || method == 'MKCOL') 'content-length': 0,
      ...headers,
    };
    Stream<List<int>>? body;
    if (file != null) {
      fields['content-length'] = await file.length();
      body = file.openRead().map((chunk) {
        resetIdle();
        return chunk;
      });
      resetIdle();
    } else if (bytes != null) {
      fields['content-length'] = bytes.length;
      body = Stream.value(
        bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
      );
    }
    try {
      var uri = base.resolve(path);
      var authenticate = true;
      for (var hop = 0; ; hop++) {
        final response = await client.c.req<ResponseBody>(
          client,
          method,
          hop == 0 ? path : uri.toString(),
          singleHop: true,
          authenticate: authenticate,
          data: body,
          cancelToken: token,
          optionsHandler: (options) {
            options.headers!.addAll(fields);
            options.followRedirects = false;
            options.responseType = ResponseType.stream;
          },
        );
        final stream = response.data!.stream;
        final code = response.statusCode!;
        onResponse(code, hop > 0);
        if (hop > 0 && const [401, 403, 404].contains(code)) {
          await stream.listen(null).cancel();
          throw DavRedirectError(
            'WebDAV 下载链接不可用 ($code)，请稍后重试',
            temporary: true,
          );
        }
        if (method != 'GET' ||
            !const [301, 302, 303, 307, 308].contains(code)) {
          return (
            statusCode: code,
            body: stream,
            contentLength:
                int.tryParse(response.headers.value('content-length') ?? '') ??
                -1,
            header: response.headers.value,
          );
        }
        await stream.listen(null).cancel();
        final location = response.headers.value('location');
        if (location == null || hop >= 4) {
          throw const DavRedirectError('WebDAV 下载重定向无效或次数过多');
        }
        final next = uri.resolve(location);
        if (next.userInfo.isNotEmpty || next.host.isEmpty) {
          throw const DavRedirectError('WebDAV 下载重定向地址无效');
        }
        // HTTP consent covers one origin and never permits a TLS downgrade.
        final sameHttpOrigin =
            uri.isScheme('http') &&
            next.isScheme('http') &&
            next.origin == base.origin;
        if (!next.isScheme('https') && !sameHttpOrigin) {
          throw const DavRedirectError('此 WebDAV 下载重定向必须使用 HTTPS');
        }
        uri = next;
        authenticate =
            authenticate &&
            uri.origin == base.origin &&
            uri.path.startsWith(base.path);
      }
    } on DioException catch (e) {
      final cause = e.error;
      if (cause is HandshakeException ||
          cause is SocketException ||
          cause is FileSystemException) {
        throw cause!;
      }
      if (const [
        DioExceptionType.connectionTimeout,
        DioExceptionType.sendTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.cancel,
      ].contains(e.type)) {
        throw TimeoutException('WebDAV 请求超时');
      }
      throw const HttpException('WebDAV 请求未完成');
    } finally {
      idle?.cancel();
    }
  }
}
