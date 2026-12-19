import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:anx_reader/models/font_model.dart';
import 'package:anx_reader/utils/font_parser.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

class FontImportResult {
  final fonts = <FontModel>[];
  final failures = <String>[];
  int added = 0;
}

class FontLibrary {
  static const bundled = 'SourceHanSerifSC-Regular.otf';
  static final _loaded = <String, Future<void>>{};
  static final _ready = SynchronousFuture<void>(null);
  static const extensions = ['ttf', 'otf'];

  static String get _language =>
      PlatformDispatcher.instance.locale.languageCode;

  static File fileOf(FontModel font) {
    if (!font.isLocal || p.basename(font.path) != font.path) {
      throw const FormatException('字体路径无效');
    }
    return File(p.join(getFontDir().path, font.path));
  }

  static bool available(FontModel font) =>
      !font.isLocal || (documentPath.isNotEmpty && fileOf(font).existsSync());

  static Stream<File> _files() async* {
    final dir = getFontDir();
    if (!await dir.exists()) return;
    await for (final entry in dir.list(followLinks: false)) {
      if (entry is File && _supported(entry.path)) yield entry;
    }
  }

  static bool _supported(String path) => extensions.contains(
    p.extension(path).toLowerCase().replaceFirst('.', ''),
  );

  static Future<List<FontModel>> list() async {
    final fonts = <FontModel>[];
    await for (final file in _files()) {
      try {
        final label = await readFontLabel(file, language: _language);
        fonts.add(FontModel.local(label, p.basename(file.path)));
      } on FormatException {
        continue;
      } on FileSystemException {
        continue;
      }
    }
    fonts.sort(
      (a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()),
    );
    return fonts;
  }

  /// Only load the chosen UI/preview face into Flutter. Reading uses the local
  /// HTTP server and never needs to register the whole library in memory.
  static Future<void> load(FontModel font) {
    if (!font.isLocal) return _ready;
    return _loaded.putIfAbsent(font.name, () async {
      try {
        final file = fileOf(font);
        await readFontLabel(file, language: _language);
        final bytes = await file.readAsBytes();
        final loader = FontLoader(font.name);
        loader.addFont(Future.value(ByteData.sublistView(bytes)));
        await loader.load();
        _loaded[font.name] = _ready;
      } catch (_) {
        _loaded.remove(font.name);
        rethrow;
      }
    });
  }

  static Future<FontImportResult?> pick() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: extensions,
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return null;
    return importFiles(result.files);
  }

  static Future<FontImportResult> importFiles(List<PlatformFile> files) async {
    final dir = getFontDir();
    await dir.create(recursive: true);
    final result = FontImportResult();
    // Scan once per batch. Hash a local file only if its size matches an
    // incoming face, and at most once even when many files have the same size.
    final bySize = <int, List<File>>{};
    final known = <String, File>{};
    await for (final file in _files()) {
      final size = await file.length();
      (bySize[size] ??= []).add(file);
    }
    for (final selected in files) {
      final name = p.basename(selected.name);
      final temp = File(p.join(dir.path, '.${const Uuid().v4()}.part'));
      try {
        if (!_supported(name)) throw const FormatException('格式不支持');
        final source = selected.path == null ? null : File(selected.path!);
        if (source != null) {
          if (await source.length() > maxFontSize) {
            throw const FormatException('超过 64 MB');
          }
          await source.copy(temp.path);
        } else {
          final bytes = selected.bytes;
          if (bytes == null || bytes.length > maxFontSize) {
            throw const FormatException('文件不可用或超过 64 MB');
          }
          await temp.writeAsBytes(bytes, flush: true);
        }
        final label = await readFontLabel(
          temp,
          language: _language,
          originalName: name,
        );
        final digest = (await sha256.bind(temp.openRead()).first).toString();
        final size = await temp.length();
        final candidates = bySize[size];
        while (!known.containsKey(digest) &&
            candidates != null &&
            candidates.isNotEmpty) {
          final old = candidates.removeLast();
          known[(await sha256.bind(old.openRead()).first).toString()] = old;
        }
        File? match = known[digest];
        if (match == null) {
          final stem = p
              .basenameWithoutExtension(name)
              .replaceAll(RegExp(r'[^A-Za-z0-9_\u4e00-\u9fff.-]'), '_');
          final safe = stem.length <= 48 ? stem : stem.substring(0, 48);
          final target = p.join(
            dir.path,
            '$safe--$digest${p.extension(name).toLowerCase()}',
          );
          if (await File(target).exists()) {
            throw const FormatException('同名文件已有其他内容');
          }
          match = await temp.rename(target);
          known[digest] = match;
          result.added++;
        }
        final font = FontModel.local(label, p.basename(match.path));
        if (!result.fonts.contains(font)) result.fonts.add(font);
      } on FormatException catch (e) {
        result.failures.add('$name · ${e.message}');
      } catch (_) {
        result.failures.add('$name · 无法读取或保存');
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    }
    return result;
  }
}
