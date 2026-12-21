import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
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
  OnlineTts? _sample;
  Completer<void>? _completion;
  Completer<void>? _paused;
  int _resumeId = 0;
  StreamSubscription<void>? _subscription;
  @override
  TtsServiceProvider get backend => _provider();
  (String, Future<Uint8List?>)? _pending;
  final _clips = <TtsRolePart, Future<Uint8List?>>{};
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
    _clips.clear();
  }

  @override
  set rate(double value) {
    Prefs().ttsRate = value;
    _settings++;
    _pending = null;
    _clips.clear();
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

  Future<Uint8List> _fetch(
    String text, {
    String? voice,
    bool preview = false,
    TtsRoleRequest? role,
  }) async {
    final service = backend;
    final bookKey = narrationBookKey;
    service.checkNarrationAccess(preview, role, bookKey);
    final part = role?.parts.length == 1 ? role?.parts.first : null;
    final bytes = await service
        .speak(
          text,
          voice,
          part?.rateFor(rate) ?? rate,
          part?.pitchFor(pitch) ?? pitch,
          preview: preview,
          role: role,
          bookKey: bookKey,
        )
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
    await _playBytes(bytes, active, preview: true);
  }

  @override
  Future<void> waitForResume() async {
    while (_paused != null) {
      await _paused!.future;
    }
  }

  Future<void> _playBytes(
    Uint8List bytes,
    bool Function() active, {
    bool preview = false,
  }) async {
    final completion = _completion = Completer<void>();
    await Future.wait<void>([
      completion.future,
      _player!.play(BytesSource(bytes, mimeType: 'audio/mpeg')).then((_) {
        if (preview && active()) {
          unawaited(_prefetch(active, _settings, completion));
        }
      }),
    ], eagerError: true);
    await waitForResume();
  }

  Future<Uint8List?> _synthesize(
    List<TtsRolePart> parts,
    bool Function() active,
  ) async {
    try {
      return await _fetch(
        parts.map((p) => p.text).join(),
        voice: parts.first.voice,
        role: TtsRoleRequest(parts, active),
      );
    } catch (_) {
      // A speculative failure only affects playback if that clip is reached.
      return null;
    }
  }

  @override
  Future<void> playRoles(
    TtsRoleLine line,
    TtsRoleLine? next,
    bool Function() active,
  ) async {
    // Native dialogue returns one MP3 with no speaker timestamps. In a book
    // keep separate playback boundaries so a tap can target the audible turn.
    final direct =
        roleBook == null &&
        backend.supportsDialogue &&
        Prefs().ttsRoleMode(backend.serviceId) == TtsRoleMode.direct;
    List<List<TtsRolePart>> clips(TtsRoleLine value) =>
        direct && value.text.length <= 2000 && value.parts.length <= 48
        ? [value.parts]
        : [
            for (final part in value.parts) [part],
          ];
    final current = clips(line);
    final window = [...current, if (next != null) ...clips(next)];
    // Queue by occurrence, not by text. Two identical replies can belong to
    // different speakers. Never synthesize beyond the next reader sentence.
    _clips.removeWhere((part, _) => !line.parts.contains(part));
    for (var i = 0; i < current.length; i++) {
      await waitForResume();
      if (!active()) return;
      for (final parts in window.skip(i).take(3)) {
        if (!active()) return;
        _clips.putIfAbsent(parts.first, () => _synthesize(parts, active));
      }
      final bytes = await _clips.remove(current[i].first);
      if (!active()) return;
      await waitForResume();
      if (!active()) return;
      if (bytes == null) throw StateError('Role synthesis failed');
      announceSpeaker(line, i);
      await _playBytes(bytes, active);
      if (!active()) return;
    }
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
    if (isPlaying) return;
    if (_sample != null) {
      await stopRolePreview();
      if (isPlaying || _paused != paused) return;
    }
    if (paused == null) {
      if (ttsStateNotifier.value == TtsStateEnum.paused) await super.resume();
      return;
    }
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
    _clips.clear();
    _finish();
    final player = _player;
    final subscription = _subscription;
    _player = null;
    _subscription = null;
    await subscription?.cancel();
    await player?.dispose();
  }

  @override
  Future<void> previewRole(TtsRolePart sample) async {
    if (_sample != null) await stopRolePreview();
    if (isPlaying) return;
    final service = backend;
    // A paused book can have an audio clip and prefetched replies pending.
    // Use a separate player so auditioning a draft never consumes either.
    final output = _sample = OnlineTts.withPlayer(
      _createPlayer,
      () async => null,
      () => service,
    )..narrationBookKey = narrationBookKey;
    bool active() =>
        _sample == output &&
        !isPlaying &&
        service.serviceId == backend.serviceId;
    try {
      await output._preparePlayer(narrating: false);
      if (!active()) return;
      final bytes = await output._fetch(
        sample.text,
        voice: sample.voice,
        preview: true,
        role: TtsRoleRequest([sample], active),
      );
      if (active()) await output._playBytes(bytes, active);
    } finally {
      if (_sample == output) await stopRolePreview();
    }
  }

  @override
  Future<void> stopRolePreview() async {
    final output = _sample;
    _sample = null;
    await output?.cancelPlayback();
  }

  Future<void> speakWithVoice(String content, String? voice) async {
    await stop();
    await _preparePlayer(narrating: false);
    final player = _player;
    final bytes = await _fetch(content, voice: voice, preview: true);
    if (player == _player) {
      await player?.play(BytesSource(bytes, mimeType: 'audio/mpeg'));
    }
  }
}
