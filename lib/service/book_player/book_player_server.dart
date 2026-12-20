import 'dart:io';

import 'package:anx_reader/service/book_player/import_session.dart';

import 'dart:typed_data';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as io;

class Server {
  static final Server _singleton = Server._internal();

  factory Server() {
    return _singleton;
  }

  Server._internal();

  HttpServer? _server;

  Future start() async {
    if (_server != null) {
      AnxLog.info(
        'Server: Existing instance detected on port ${_server?.port}, restarting',
      );
      await stop();
    }

    var handler = const shelf.Pipeline().addHandler(_handleRequests);

    int port = Prefs().lastServerPort;

    try {
      _server = await io.serve(handler, '127.0.0.1', port);
    } catch (e, s) {
      AnxLog.warning(
        'Server: Failed to bind to port $port, trying random port $e',
        s,
      );
      _server = await io.serve(handler, '127.0.0.1', 0);
    }

    Prefs().lastServerPort = _server!.port;
    AnxLog.info(
      'Server: Serving at http://${_server?.address.host}:${_server?.port}',
    );
  }

  int get port {
    return _server!.port;
  }

  Future stop() async {
    if (_server == null) {
      return;
    }
    final stoppedPort = _server!.port;
    await _server?.close(force: true);
    _server = null;
    AnxLog.info('Server: Server stopped (port $stoppedPort)');
  }

  Future<String> _loadAsset(String path) async {
    return await rootBundle.loadString(path);
  }

  final imports = ImportFiles();

  Future<shelf.Response> _handleRequests(shelf.Request request) async {
    final uriPath = request.requestedUri.path;
    final input = imports.lookup(uriPath.substring(1));

    if (input != null) {
      return serveBookBytes(input, request);
    }

    if (uriPath.startsWith('/book/')) {
      return _handleBookRequest(request);
    } else if (uriPath.startsWith('/js/')) {
      String content = await _loadAsset('assets/js/${path.basename(uriPath)}');
      return shelf.Response.ok(
        content,
        headers: {'Content-Type': 'application/javascript'},
      );
    } else if (uriPath.startsWith('/fonts/')) {
      Directory fontDir = getFontDir();
      final segments = request.requestedUri.pathSegments;
      if (segments.length != 2 ||
          segments.last.contains(RegExp(r'[/\\\x00]'))) {
        return shelf.Response.notFound('Font not found');
      }
      final ext = path.extension(segments.last).toLowerCase();
      final file = File(path.join(fontDir.path, segments.last));
      if (!const {'.otf', '.ttf'}.contains(ext) ||
          await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file) {
        return shelf.Response.notFound('Font not found');
      }
      return shelf.Response.ok(
        file.openRead(),
        headers: {
          'Content-Type': ext == '.ttf' ? 'font/ttf' : 'font/otf',
          'Access-Control-Allow-Origin': '*',
          'cache-control': 'public, max-age=31536000',
        },
      );
    } else if (uriPath.startsWith('/foliate-js/')) {
      if (uriPath.endsWith('.epub') || uriPath.endsWith('.bcmap')) {
        final file = await rootBundle.load(
          'assets/foliate-js/${uriPath.substring(12)}',
        );
        return shelf.Response.ok(
          file.buffer.asUint8List(file.offsetInBytes, file.lengthInBytes),
          headers: {
            'Content-Type': uriPath.endsWith('.bcmap')
                ? 'application/octet-stream'
                : 'application/epub+zip',
            'Access-Control-Allow-Origin': '*', // Add this line
          },
        );
      }
      String content = await _loadAsset(
        'assets/foliate-js/${uriPath.substring(12)}',
      );

      // Determine content type based on file extension
      String contentType;
      if (uriPath.endsWith('.html')) {
        contentType = 'text/html';
      } else if (uriPath.endsWith('.css')) {
        contentType = 'text/css';
      } else if (uriPath.endsWith('.js')) {
        contentType = 'application/javascript';
      } else if (uriPath.endsWith('.json')) {
        contentType = 'application/json';
      } else {
        contentType = 'application/octet-stream';
      }

      return shelf.Response.ok(content, headers: {'Content-Type': contentType});
    } else if (uriPath.startsWith('/bgimg/')) {
      return await _handleBgimgRequest(request);
    } else {
      return shelf.Response.ok(
        'Request for "${request.url}"',
        headers: {'Access-Control-Allow-Origin': '*'},
      );
    }
  }

  Future<shelf.Response> _handleBookRequest(shelf.Request request) {
    final bookPath = Uri.decodeComponent(request.url.path.substring(5));
    return serveBookBytes(File(bookPath), request);
  }

  Future<shelf.Response> _handleBgimgRequest(shelf.Request request) async {
    final bgimgPath = Uri.decodeComponent(request.url.path.substring(6));
    ByteBuffer? file;
    if (bgimgPath.startsWith('assets/')) {
      file = (await rootBundle.load(bgimgPath.substring(7))).buffer;
    } else if (bgimgPath.startsWith('local/')) {
      final path =
          getBgimgDir().path + Platform.pathSeparator + bgimgPath.substring(6);
      file = (await File(path).readAsBytes()).buffer;
    } else {
      return shelf.Response.notFound('Bgimg not found');
    }
    final headers = {
      'Content-Type': 'image/png',
      'Access-Control-Allow-Origin': '*',
    };
    return shelf.Response.ok(file.asUint8List(), headers: headers);
  }
}

/// A single inclusive HTTP range maps to an exclusive end offset in openRead.
/// Multipart or unsupported units are served as a normal full response.
Future<shelf.Response> serveBookBytes(File file, shelf.Request request) async {
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file) {
    return shelf.Response.notFound('Book not found');
  }
  final size = stat.size;
  final headers = {
    'Content-Type': path.extension(file.path).toLowerCase() == '.pdf'
        ? 'application/pdf'
        : 'application/octet-stream',
    'Cache-Control': 'no-store',
    'Accept-Ranges': 'bytes',
    'Content-Length': '$size',
  };
  final range = request.headers['range'];
  final match = range == null || request.headers.containsKey('if-range')
      ? null
      : RegExp(
          r'^bytes=(\d*)-(\d*)$',
          caseSensitive: false,
        ).firstMatch(range.trim());
  var start = 0, end = size;
  if (match != null && request.method == 'GET') {
    final first = int.tryParse(match[1]!);
    final last = int.tryParse(match[2]!);
    if (match[1]!.isEmpty && last != null) {
      start = last >= size ? 0 : size - last;
    } else {
      start = first ?? size;
      if (last != null && last < size) end = last + 1;
    }
    if (start >= end) {
      return shelf.Response(
        416,
        headers: {'Content-Range': 'bytes */$size', 'Accept-Ranges': 'bytes'},
      );
    }
    headers['Content-Length'] = '${end - start}';
    headers['Content-Range'] = 'bytes $start-${end - 1}/$size';
    return shelf.Response(
      206,
      headers: headers,
      body: file.openRead(start, end),
    );
  }
  return shelf.Response.ok(
    request.method == 'HEAD' ? null : file.openRead(),
    headers: headers,
  );
}
