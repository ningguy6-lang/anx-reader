import 'dart:async';
import 'dart:io';

import 'package:anx_reader/service/local_library/files.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

/// Each local HTTP URL stays valid only for its own metadata request.
class ImportFiles {
  final _entries = <String, File>{};
  String add(File file) {
    final key =
        'import-${const Uuid().v4()}${p.extension(file.path).toLowerCase()}';
    _entries[key] = file;
    return key;
  }

  File? lookup(String key) => _entries[key];
  void remove(String key) => _entries.remove(key);
}

typedef Metadata = Map<String, dynamic>;
typedef StartImport = Future<void> Function(
  String key,
  void Function(Metadata) ready,
  void Function() failed,
);

class ImportSession {
  ImportSession(this.files, {this.timeout = const Duration(seconds: 30)});
  final ImportFiles files;
  final Duration timeout;
  final _response = Completer<Metadata>();
  bool _started = false, _closed = false;
  bool get active => !_closed && !_response.isCompleted;
  bool cancelled = false;
  void cancel() {
    cancelled = true;
    if (!_started) {
      _closed = true;
      return;
    }
    if (active) _response.completeError(StateError('导入已停止'));
  }

  Future<Metadata> inspect(
    File file,
    StartImport start,
    Future<void> Function() dispose,
  ) async {
    if (_started || _closed) throw StateError('导入请求不可重用');
    _started = true;
    final key = files.add(file);
    try {
      final pending = _response.future.timeout(timeout);
      unawaited(
        Future<void>.sync(
          () => start(key, (data) {
            if (active) _response.complete(Map.unmodifiable(data));
          }, cancel),
        ).catchError((Object _) => cancel()),
      );
      return await pending;
    } finally {
      _closed = true;
      files.remove(key);
      await dispose();
    }
  }

  // The picker, drop target and share sheet all lend their files. Only this
  // unique workspace can be removed, including partial TXT conversions.
  static Future<T> withCopy<T>(
    File original,
    Directory cache,
    Future<T> Function(File staged, Directory directory) operation,
  ) async {
    final root = LibraryObjects.current?.root;
    final directory = root == null
        ? await cache.createTemp('anx-import-')
        : await root.createTemp('.anx-import-');
    try {
      final copy = await original.copyContent(
        File(p.join(directory.path, p.basename(original.path))),
      );
      return await operation(copy, directory);
    } finally {
      if (await directory.exists()) await directory.delete(recursive: true);
    }
  }
}
