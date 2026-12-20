import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

final libraryFilesProvider = Provider<LibraryFiles>(
  (_) => LibraryFiles.instance,
);

typedef SizedFile = ({File file, int? size});

Future<List<SizedFile>> scanLibraryDirectory(
  Directory dir, {
  bool recursive = true,
}) async {
  if (!await dir.exists()) return const [];
  final entries = <SizedFile>[];
  await for (final item in dir.list(recursive: recursive, followLinks: false)) {
    if (item is! File) continue;
    int? size;
    try {
      size = await item.length();
    } on FileSystemException {
      /* Removed during a scan or unreadable. */
    }
    entries.add((file: item, size: size));
  }
  entries.sort((a, b) {
    final order = (b.size ?? -1).compareTo(a.size ?? -1);
    return order == 0 ? a.file.path.compareTo(b.file.path) : order;
  });
  return List.unmodifiable(entries);
}

/// Only a display hint. A transfer rechecks the actual file before acting.
class LibraryFiles {
  static final instance = LibraryFiles();
  LibraryFiles({Future<bool> Function(String)? exists})
    : _exists = exists ?? ((path) => File(path).exists());
  final Future<bool> Function(String) _exists;
  final _cache = <String, ({String? edition, Future<bool> result})>{};
  final _pending = Queue<Future<void> Function()>();
  var _running = 0;
  void invalidate([String? path]) {
    if (path == null) {
      _cache.clear();
    } else {
      _cache.remove(path);
    }
  }

  Future<bool> local(String path, {String? edition}) {
    final cached = _cache.remove(path);
    if (cached != null && cached.edition == edition) {
      _cache[path] = cached;
      return cached.result;
    }
    if (_cache.length >= 1024) _cache.remove(_cache.keys.first);
    final result = Completer<bool>();
    _cache[path] = (edition: edition, result: result.future);
    _pending.add(() async {
      try {
        result.complete(await _exists(path));
      } catch (e, stack) {
        if (identical(_cache[path]?.result, result.future)) invalidate(path);
        result.completeError(e, stack);
      }
    });
    _drain();
    return result.future;
  }

  void _drain() {
    while (_running < 6 && _pending.isNotEmpty) {
      _running++;
      _pending.removeFirst()().whenComplete(() {
        _running--;
        _drain();
      });
    }
  }
}
