import 'package:anx_reader/models/toc_item.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'book_toc.g.dart';

@Riverpod(keepAlive: true)
class BookToc extends _$BookToc {
  @override
  List<TocItem> build() {
    return [];
  }

  String? bookKey;
  void setToc(List<TocItem> tocItems, {String? sourceKey}) {
    bookKey = sourceKey;
    state = tocItems;
  }

  Future<void> refresh(String bookId) async {
    final handle = ref.read(readerRoutesProvider).current;
    if (handle?.bookId.toString() == bookId) handle?.player?.refreshToc();
  }
}
