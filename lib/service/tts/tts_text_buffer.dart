import 'dart:async';
import 'dart:collection';

import 'package:anx_reader/service/tts/models/tts_sentence.dart';

typedef TtsTextBatch = ({List<TtsSentence> sentences, bool complete});

/// A reader owns its unsynthesized text. The live renderer is authoritative in
/// the foreground. While hidden, only actual playback consumes the local queue.
class TtsTextBuffer {
  TtsTextBuffer({
    required this.load,
    required this.restore,
    required this.autoNext,
    required this.background,
  });

  final Future<TtsTextBatch?> Function(bool autoNext) load;
  final Future<bool> Function(String cfi) restore;
  final bool Function() autoNext;
  final bool Function() background;
  final _queue = ListQueue<TtsSentence>();
  int _generation = 0;
  bool? _completeFor;
  Future<void>? _loading;
  String? _position;
  Future<bool>? _restoring;

  void _clear() {
    _queue.clear();
    _completeFor = null;
    _loading = null;
  }

  Future<void> _fill(int generation) async {
    final cross = autoNext();
    try {
      final batch = await load(cross);
      if (generation != _generation ||
          batch == null ||
          batch.sentences.any((s) => s.cfi == null)) {
        return;
      }
      _clear();
      _queue.addAll(batch.sentences);
      if (batch.complete) _completeFor = cross;
    } catch (_) {
      // Optional read-ahead. The normal reader can still supply the next line.
    }
  }

  // Role analysis can look ahead without moving the cursor or reading the
  // next chapter. Return a copy because playback consumes the same queue.
  Future<List<String>> rolePreview() async {
    final generation = _generation;
    if (_queue.isEmpty && _loading != null) {
      await _loading!.timeout(const Duration(seconds: 1), onTimeout: () {});
    }
    if (generation != _generation) return const [];
    return _queue
        .takeWhile((s) => !s.startsSection)
        .take(7)
        .map((s) => s.text)
        .toList(growable: false);
  }

  // The renderer can be asleep or behind the consumed background queue.
  List<String?> rolePositions(String? foregroundCfi) => [
    _position ?? foregroundCfi,
    ..._queue.takeWhile((s) => !s.startsSection).take(7).map((s) => s.cfi),
  ];

  // Online synthesis may only look one sentence ahead in the current section.
  String? get preview {
    if (_queue.isEmpty) return _position != null ? '' : null;
    final next = _queue.first;
    return next.startsSection ? '' : next.text;
  }

  Future<String> next(Future<String> Function() advance) async {
    // The screen can go dark before the first read-ahead has returned.
    if (background() && _queue.isEmpty && _loading != null) {
      final generation = _generation;
      await _loading!.timeout(const Duration(seconds: 1), onTimeout: () {});
      if (_generation != generation) return '';
    }
    if (background()) {
      if (_queue.isNotEmpty) {
        if (_queue.first.startsSection && !autoNext()) return '';
        final sentence = _queue.removeFirst();
        _position = sentence.cfi!;
        return sentence.text;
      }
      if (_completeFor == autoNext()) return '';
    }
    return move(advance, forward: true);
  }

  Future<String> move(
    Future<String> Function() navigate, {
    bool forward = false,
  }) async {
    final generation = ++_generation;
    if (!forward) _clear();
    final restored = await synchronize();
    if (generation != _generation) return '';
    if (!restored) throw StateError('Could not restore narration position');
    final text = await navigate();
    if (generation != _generation) return '';
    if (_queue.isNotEmpty && _queue.first.text == text) {
      _queue.removeFirst();
    } else {
      _clear();
    }
    if (text.isNotEmpty && _queue.isEmpty && _completeFor != autoNext()) {
      _loading = _fill(generation);
    }
    return text;
  }

  Future<bool> synchronize() async {
    while (_restoring != null) {
      if (!await _restoring!) return false;
    }
    final target = _position;
    if (target == null) return true;
    final request = _restoring = _restore(target);
    try {
      return await request;
    } finally {
      _restoring = null;
    }
  }

  Future<bool> _restore(String target) async {
    try {
      final success = await restore(target);
      if (success && _position == target) _position = null;
      return success;
    } catch (_) {
      // The view may still be suspended or already torn down. Never advance
      // from its stale cursor if restoration failed.
      return false;
    }
  }

  Future<void> stop(Future<void> Function() clearHighlight) async {
    final generation = ++_generation;
    _clear();
    try {
      await synchronize();
    } finally {
      if (generation == _generation) {
        _position = null;
        await clearHighlight();
      }
    }
  }
}
