import 'dart:io';

import 'package:anx_reader/service/local_library/files.dart';
import 'package:path/path.dart' as path;
import 'package:shelf/shelf.dart' as shelf;

/// A single inclusive HTTP range maps to an exclusive end offset in openContent.
/// Multipart or unsupported units are served as a normal full response.
Future<shelf.Response> serveBookBytes(File file, shelf.Request request) async {
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file) {
    return shelf.Response.notFound('Book not found');
  }
  final size = await file.contentLength();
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
      body: file.openContent(start, end),
    );
  }
  return shelf.Response.ok(
    request.method == 'HEAD' ? null : file.openContent(),
    headers: headers,
  );
}
