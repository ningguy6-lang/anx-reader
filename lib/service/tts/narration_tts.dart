import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:flutter/foundation.dart';

/// The playback loop alone owns the reader cursor. Native start callbacks and
/// speculative network requests must never advance a sentence.
abstract class NarrationTts extends BaseTts {
  late Function _here;
  late Function _next;
  late Function _previous;
  int _generation = 0;
  String? _text;
  bool _running = false;

  @override
  final ttsStateNotifier = ValueNotifier(TtsStateEnum.stopped);
  @override
  void updateTtsState(TtsStateEnum state) => ttsStateNotifier.value = state;
  @override
  bool get isPlaying => ttsStateNotifier.value == TtsStateEnum.playing;
  @override
  String? get currentVoiceText => _text;
  @override
  double get rate => Prefs().ttsRate;
  @override
  double get pitch => Prefs().ttsPitch;
  @override
  double get volume => Prefs().ttsVolume;

  @override
  Future<void> init(
    Function getCurrentText,
    Function getNextText,
    Function getPrevText,
  ) async {
    _here = getCurrentText;
    _next = getNextText;
    _previous = getPrevText;
  }

  Future<void> preparePlayback();
  Future<void> playSentence(String text, bool Function() active);
  Future<void> cancelPlayback();

  @override
  Future<void> speak({String? content}) => _run(
    content == null ? _here : () => content,
    fromReader: content == null,
  );

  Future<void> _run(Function start, {bool fromReader = false}) async {
    if (_running) return;
    _running = true;
    final generation = ++_generation;
    bool active() => generation == _generation;
    updateTtsState(TtsStateEnum.playing);
    try {
      await preparePlayback();
      if (!active()) return;
      String? sentence = await start();
      if (active() && (sentence == null || sentence.isEmpty) && fromReader) {
        sentence = await _next();
      }
      while (active() && sentence != null && sentence.isNotEmpty) {
        _text = sentence;
        await playSentence(sentence, active);
        if (!active()) return;
        sentence = await _next();
      }
    } catch (_) {
      if (active()) onPlaybackError?.call();
    } finally {
      if (active()) {
        onPlaybackEnded?.call();
        await stop();
      }
    }
  }

  Future<void> _interrupt(TtsStateEnum state) async {
    ++_generation;
    _running = false;
    if (state == TtsStateEnum.stopped) _text = null;
    updateTtsState(state);
    await cancelPlayback();
  }

  @override
  Future<void> stop() => _interrupt(TtsStateEnum.stopped);
  @override
  Future<void> pause() => _interrupt(TtsStateEnum.paused);
  @override
  Future<void> resume() => speak(content: _text);

  Future<void> _move(Function target) async {
    final generation = _generation + 1;
    await stop();
    if (_generation == generation) unawaited(_run(target));
  }

  @override
  Future<void> next() => _move(_next);
  @override
  Future<void> prev() => _move(_previous);
  @override
  Future<void> restart() async {
    if (!_running) return;
    final current = _text;
    await _move(current == null ? _here : () => current);
  }

  @override
  Future<void> dispose() => stop();
}
