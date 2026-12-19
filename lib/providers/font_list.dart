import 'package:anx_reader/models/font_model.dart';
import 'package:anx_reader/service/font.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'font_list.g.dart';

@Riverpod(keepAlive: true)
class FontList extends _$FontList {
  @override
  Future<List<FontModel>> build() => loadFonts();

  Future<List<FontModel>> loadFonts() async => [
    FontModel.system,
    ...await FontLibrary.list(),
  ];

  Future<void> refresh() async {
    state = AsyncData(await loadFonts());
  }
}
