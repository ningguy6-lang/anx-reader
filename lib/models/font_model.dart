import 'dart:convert';

import 'package:anx_reader/service/book_player/book_player_server.dart';
import 'package:crypto/crypto.dart';

enum FontScope { reading, book, app }

/// Paths in preferences are local file names. The loopback port is session
/// specific, and a directory listing index is not a stable font family.
class FontModel {
  const FontModel({
    required this.label,
    required this.name,
    required this.path,
  });

  static const automatic = FontModel(label: '跟随排版', name: 'auto', path: 'auto');
  static const book = FontModel(label: '跟随原书', name: 'book', path: 'book');
  static const system = FontModel(
    label: '系统字体',
    name: 'system',
    path: 'system',
  );

  factory FontModel.local(String label, String filename) {
    if (filename.contains(RegExp(r'[/\\\x00]')) ||
        !RegExp(r'\.(ttf|otf)$', caseSensitive: false).hasMatch(filename)) {
      throw const FormatException('字体文件名无效');
    }
    final family = 'anxFont${sha256.convert(utf8.encode(filename))}';
    return FontModel(label: label, name: family, path: filename);
  }

  final String label;
  final String name;
  final String path;

  bool get isLocal => name != 'auto' && name != 'book' && name != 'system';
  String get readerPath {
    if (!isLocal) return '';
    final encoded = Uri.encodeComponent(path).replaceAll("'", '%27');
    return 'http://127.0.0.1:${Server().port}/fonts/$encoded';
  }

  Map<String, String> get readerStyle => {
    'fontName': name,
    'fontPath': readerPath,
  };

  String toJson() => jsonEncode({'label': label, 'name': name, 'path': path});

  factory FontModel.fromJson(String encoded) {
    final json = jsonDecode(encoded) as Map<String, dynamic>;
    if (json['name'] == 'auto') return automatic;
    if (json['name'] == 'book') return book;
    if (json['name'] == 'system') return system;
    return FontModel.local(json['label'] as String, json['path'] as String);
  }

  @override
  bool operator ==(Object other) => other is FontModel && path == other.path;

  @override
  int get hashCode => path.hashCode;
}
