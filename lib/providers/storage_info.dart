import 'package:anx_reader/service/library_files.dart';

import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:path/path.dart' as p;

import 'package:anx_reader/models/storege_info_model.dart';
import 'package:anx_reader/providers/font_list.dart';
import 'package:anx_reader/utils/get_path/databases_path.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/utils/get_path/get_cache_dir.dart';
import 'package:anx_reader/utils/get_path/log_file.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'storage_info.g.dart';

@riverpod
class StorageInfo extends _$StorageInfo {
  final _files = <String, Future<List<SizedFile>>>{};
  Future<List<SizedFile>> _scan(Directory dir) =>
      _files.putIfAbsent(dir.path, () => scanLibraryDirectory(dir));
  Future<int> _total(Directory dir) async =>
      (await _scan(dir)).fold<int>(0, (total, f) => total + (f.size ?? 0));
  @override
  Future<StorageInfoModel> build() async {
    _files.clear();
    return StorageInfoModel(
      databaseSize: await calculatePathSize(await getAnxDataBasesDir()),
      booksSize: await _total(getFileDir()),
      fontSize: await _total(getFontDir()),
      cacheSize: await calculatePathSize(
        await getAnxCacheDir(),
        recursive: true,
      ),
      logSize: await (await getLogFile()).length(),
      coverSize: await _total(getCoverDir()),
    );
  }

  Future<bool> clearCache() async {
    try {
      final cacheDir = await getAnxCacheDir();
      if (!await cacheDir.exists()) return true;
      await for (final entity in cacheDir.list(followLinks: false)) {
        await entity.delete(recursive: entity is Directory);
      }
      if (ref.mounted) ref.invalidateSelf();

      return true;
    } catch (e) {
      AnxLog.severe('StorageInfo clearCache error: $e');
      return false;
    }
  }

  Future<int> calculatePathSize(Directory dir, {bool recursive = false}) async {
    final files = await scanLibraryDirectory(dir, recursive: recursive);
    return files.fold<int>(0, (total, f) => total + (f.size ?? 0));
  }

  Future<List<SizedFile>> listBookFiles() => _scan(getFileDir());
  Future<List<SizedFile>> listFontFiles() => _scan(getFontDir());
  Future<List<SizedFile>> listCoverFiles() => _scan(getCoverDir());

  Future<void> deleteFile(File file) async {
    await file.delete();
    LibraryFiles.instance.invalidate(file.path);
    if (p.equals(file.parent.path, getFontDir().path)) {
      await Prefs().forgetFont(p.basename(file.path));
      ref.invalidate(fontListProvider);
    }
    if (ref.mounted) ref.invalidateSelf();
  }
}
