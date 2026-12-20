import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/models/tts_voice.dart';
import 'package:anx_reader/service/tts/narration_tts.dart';
import 'package:anx_reader/service/tts/tts_service.dart';
import 'package:anx_reader/service/tts/tts_service_provider.dart';
import 'package:audioplayers/audioplayers.dart';

class OnlineTts extends NarrationTts {
  static final _instance = OnlineTts.withPlayer(
    () => AudioPlayer(),
    () async => null,
    () => getTtsService(Prefs().ttsService).provider,
  );
  factory OnlineTts() => _instance;
  OnlineTts.withPlayer(this._createPlayer, this._preview, this._provider);
  final AudioPlayer Function() _createPlayer;
  final Future<String?> Function() _preview;
  Future<String?> Function()? readerPreview;
  final TtsServiceProvider Function() _provider;

  AudioPlayer? _player;
  Completer<void>? _completion;
  Completer<void>? _paused;
  int _resumeId = 0;
  StreamSubscription<void>? _subscription;
  TtsServiceProvider get backend => _provider();
  (String, Future<Uint8List?>)? _pending;
  int _settings = 0;

  @override
  set volume(double value) {
    Prefs().ttsVolume = value;
    _player?.setVolume(value);
  }

  @override
  set pitch(double value) {
    Prefs().ttsPitch = value;
    _settings++;
    _pending = null;
  }

  @override
  set rate(double value) {
    Prefs().ttsRate = value;
    _settings++;
    _pending = null;
  }

  @override
  Future<List<TtsVoice>> getVoices() => backend.getVoices();

  @override
  Future<void> preparePlayback() async {
    await _preparePlayer(narrating: true);
  }

  Future<void> _preparePlayer({required bool narrating}) async {
    if (_player != null) await cancelPlayback();
    final player = _player = _createPlayer();
    // The reader's AudioSession owns focus across sentences. A second
    // Android focus listener on the MP3 player could restart a paused clip.
    if (narrating && Platform.isAndroid) {
      await player.setAudioContext(
        AudioContext(
          android: const AudioContextAndroid(
            audioFocus: AndroidAudioFocus.none,
            contentType: AndroidContentType.speech,
          ),
        ),
      );
      if (player != _player) return;
    }
    _subscription = player.onPlayerComplete.listen(
      (_) {
        if (player == _player) _finish();
      },
      onError: (Object error) {
        if (player == _player && _completion?.isCompleted == false) {
          _completion!.completeError(StateError('Audio playback failed'));
        }
      },
    );
    await player.setReleaseMode(ReleaseMode.stop);
    if (player == _player) await player.setVolume(volume);
  }

  void _finish() {
    final completion = _completion;
    if (completion != null && !completion.isCompleted) completion.complete();
    _completion = null;
  }

  Future<Uint8List> _fetch(String text, [String? voice]) async {
    final bytes = await backend
        .speak(text, voice, rate, pitch)
        .timeout(const Duration(seconds: 45));
    if (bytes.isEmpty) throw StateError('Empty speech');
    return bytes;
  }

  // Only look ahead within the current document. A new chapter is fetched
  // after playback finishes and the reader actually advances to that chapter.
  Future<void> _prefetch(
    bool Function() active,
    int settings,
    Completer<void> playing,
  ) async {
    try {
      final next = await (readerPreview ?? _preview)();
      if (!active() ||
          !isPlaying ||
          playing.isCompleted ||
          settings != _settings ||
          next == null ||
          next.trim().isEmpty) {
        return;
      }
      _pending = (next, _tryFetch(next));
    } catch (_) {
      // A missing preview is fine. The playback loop can fetch on demand.
    }
  }

  Future<Uint8List?> _tryFetch(String text) async {
    try {
      return await _fetch(text);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> playSentence(String text, bool Function() active) async {
    if (_paused != null) await _paused!.future;
    if (!active()) return;
    final pending = _pending;
    _pending = null;
    final bytes = pending != null && pending.$1 == text
        ? await pending.$2
        : await _fetch(text);
    if (_paused != null) await _paused!.future;
    if (!active()) return;
    if (bytes == null) throw StateError('Speech request failed');
    final completion = _completion = Completer<void>();
    await Future.wait<void>([
      completion.future,
      _player!.play(BytesSource(bytes, mimeType: 'audio/mpeg')).then((_) {
        if (active()) unawaited(_prefetch(active, _settings, completion));
      }),
    ], eagerError: true);
    if (_paused != null) await _paused!.future;
  }

  @override
  Future<void> pause() async {
    if (!isPlaying) return;
    _resumeId++;
    _paused ??= Completer<void>();
    updateTtsState(TtsStateEnum.paused);
    if (_completion != null) await _player?.pause();
  }

  @override
  Future<void> resume() async {
    final paused = _paused;
    if (paused == null || isPlaying) return;
    final request = ++_resumeId;
    updateTtsState(TtsStateEnum.playing);
    try {
      if (_completion != null) await _player?.resume();
    } catch (_) {
      if (_resumeId == request && _paused == paused) {
        onPlaybackError?.call();
        onPlaybackEnded?.call();
        await stop();
      }
      return;
    }
    if (_paused != paused || _resumeId != request) return;
    _paused = null;
    paused.complete();
  }

  @override
  Future<void> cancelPlayback() async {
    _paused?.complete();
    _paused = null;
    _pending = null;
    _finish();
    final player = _player;
    final subscription = _subscription;
    _player = null;
    _subscription = null;
    await subscription?.cancel();
    await player?.dispose();
  }

  Future<void> speakWithVoice(String content, String? voice) async {
    await stop();
    await _preparePlayer(narrating: false);
    final player = _player;
    final bytes = await _fetch(content, voice);
    if (player == _player) {
      await player?.play(BytesSource(bytes, mimeType: 'audio/mpeg'));
    }
  }
}
