import 'package:anx_reader/page/book_player/epub_player.dart';
import 'package:anx_reader/page/reading_page.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final readerRoutesProvider = Provider<ReaderRoutes>((ref) => ReaderRoutes());

/// A route owns both keys. Delayed callbacks are valid only during the same
/// activation, including when a nested reader has since been closed.
class ReaderHandle {
  ReaderHandle(this.bookId);
  final int bookId;
  final pageKey = GlobalKey<ReadingPageState>();
  final playerKey = GlobalKey<EpubPlayerState>();
  int _generation = 0;
  bool _active = false;
  bool get active => _active;
  bool Function() capture() {
    final token = _generation;
    return () => _active && token == _generation;
  }

  EpubPlayerState? get player => _active ? playerKey.currentState : null;
  String? get privacyKey => player?.widget.book.privacyKey;
  ReadingPageState? get page => _active ? pageKey.currentState : null;
}

class ReaderRoutes {
  final _routes = <ReaderHandle>[];
  ReaderHandle? get current => _routes.lastOrNull;
  ReaderHandle push(int bookId) {
    current?._active = false;
    final handle = ReaderHandle(bookId).._active = true;
    _routes.add(handle);
    return handle;
  }

  bool pop(ReaderHandle handle) {
    final top = identical(current, handle);
    if (!_routes.remove(handle)) return false;
    handle._active = false;
    handle._generation++;
    if (top && current != null) {
      current!._generation++;
      current!._active = true;
    }
    return top;
  }
}

/// InheritedTheme is also captured by Flutter dialogs and bottom sheets.
class ReaderScope extends InheritedTheme {
  const ReaderScope({super.key, required this.handle, required super.child});
  final ReaderHandle handle;
  static ReaderHandle? of(BuildContext context) => context.mounted
      ? context.getInheritedWidgetOfExactType<ReaderScope>()?.handle
      : null;
  @override
  Widget wrap(BuildContext context, Widget child) =>
      ReaderScope(handle: handle, child: child);
  @override
  bool updateShouldNotify(ReaderScope oldWidget) => oldWidget.handle != handle;
}
