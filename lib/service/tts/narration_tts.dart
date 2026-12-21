import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/tts_role_book.dart';
import 'package:anx_reader/service/tts/tts_roles.dart';
import 'package:anx_reader/service/tts/tts_service_provider.dart';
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
  TtsCast? _cast;
  String? narrationBookKey;
  TtsRoleBook? roleBook;
  TtsRoleSession? _roles;
  final analyzingRoles = ValueNotifier(false);
  Future<List<String>> Function()? rolePreview;
  List<String?> Function()? rolePositions;
  final currentSpeaker = ValueNotifier<TtsSpeaking?>(null);
  TtsRoleLine? _replay;
  List<TtsSpeakerChoice> get speakers => _cast?.characters ?? const [];

  void announceSpeaker(TtsRoleLine line, int index) {
    if (isPlaying) currentSpeaker.value = TtsSpeaking(line, index);
  }

  void _clearSpeaker() {
    _roles?.cancel();
    _roles = null;
    currentSpeaker.value = null;
    _replay = null;
  }

  /// The handler pauses before the picker opens. Discard buffered audio and
  /// predictions before replaying from the same reader cursor, never _next.
  Future<bool> correctSpeaker(TtsSpeaking turn, String name) async {
    final cast = _cast;
    final generation = _generation + 1;
    bool pending() =>
        identical(currentSpeaker.value, turn) &&
        ttsStateNotifier.value == TtsStateEnum.paused &&
        identical(_cast, cast) &&
        (canContinue?.call() ?? true);
    if (cast == null || !pending()) return false;
    await _interrupt(TtsStateEnum.paused);
    if (generation != _generation || !pending()) return false;
    final corrected = await cast.correct(turn, name);
    if (generation != _generation || !pending()) return false;
    _replay = corrected;
    currentSpeaker.value = TtsSpeaking(corrected, turn.index);
    return true;
  }

  VoidCallback? onRoleFallback;
  bool Function()? canContinue;
  TtsServiceProvider get backend;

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
    _cast = null;
    _clearSpeaker();
  }

  Future<void> preparePlayback();
  Future<void> playSentence(String text, bool Function() active);
  Future<void> playRoles(
    TtsRoleLine line,
    TtsRoleLine? next,
    bool Function() active,
  );
  Future<void> cancelPlayback();
  Future<void> previewRole(TtsRolePart sample);
  Future<void> stopRolePreview();
  Future<void> waitForResume() async {}

  Future<TtsCast> createCast() async {
    final voices = await getVoices().timeout(const Duration(seconds: 12));
    final narrator = backend.getSelectedVoice();
    // Custom endpoints can have a single private voice outside the preset list.
    // Preserve its identifier and vary delivery instead of inventing a voice.
    final known = voices.any((v) => v.shortName == narrator);
    return TtsCast(narrator, known ? voices : const []);
  }

  Future<void> changeRoles() async {
    _cast = null;
    _clearSpeaker();
    if (isPlaying) {
      await restart();
    } else if (ttsStateNotifier.value == TtsStateEnum.paused) {
      await _interrupt(TtsStateEnum.paused);
    }
  }

  void clearRoleContext() {
    _cast = null;
    _clearSpeaker();
    roleBook = null;
    narrationBookKey = null;
    rolePreview = null;
    rolePositions = null;
    canContinue = null;
    onRoleFallback = null;
  }

  @override
  Future<void> speak({String? content}) => _run(
    content == null ? _here : () => content,
    fromReader: content == null,
  );

  Future<List<String>> _previewRoles() async {
    final generation = _generation;
    final lines = await rolePreview?.call();
    if (generation == _generation) await waitForResume();
    return lines ?? const [];
  }

  Future<void> _run(Function start, {bool fromReader = false}) async {
    if (_running) return;
    _running = true;
    final generation = ++_generation;
    bool active() => generation == _generation;
    updateTtsState(TtsStateEnum.playing);
    try {
      final mode = Prefs().ttsRoleMode(backend.serviceId);
      final privacy = Prefs().aiPrivacy;
      final external =
          backend.serviceId != 'system' || mode == TtsRoleMode.assisted;
      if (external) {
        privacy.require(
          AiData.bookText,
          bookKey: narrationBookKey,
          extra: AiExtra.narration,
        );
      }
      bool allowed() =>
          active() &&
          (canContinue?.call() ?? true) &&
          (!external ||
              Prefs().aiPrivacy.stillAllows(AiData.bookText, privacy));
      await stopRolePreview();
      if (!allowed()) return;
      await preparePlayback();
      if (!allowed()) return;
      String? sentence = await start();
      if (active() && (sentence == null || sentence.isEmpty) && fromReader) {
        sentence = await _next();
      }
      while (active() && sentence != null && sentence.isNotEmpty) {
        _text = sentence;
        if (mode == TtsRoleMode.off) {
          await playSentence(sentence, allowed);
        } else {
          await waitForResume();
          if (!allowed()) return;
          if (_roles == null) {
            final book = roleBook;
            final cast = _cast ?? await createCast();
            if (!allowed()) return;
            if (_cast == null &&
                book != null &&
                book.serviceId == backend.serviceId) {
              await cast.restore(book);
              if (!allowed()) return;
            }
            _cast = cast;
            _roles = TtsRoleSession(
              mode: mode,
              bookKey: narrationBookKey,
              cast: cast,
              positions: rolePositions,
              preview: _previewRoles,
              onFallback: () => onRoleFallback?.call(),
            );
          }
          final roles = _roles!;
          final replay = _replay;
          _replay = null;
          final TtsRoleLine? line;
          if (replay != null && replay.text == sentence) {
            roles.replay(replay);
            currentSpeaker.value = null;
            line = replay;
          } else {
            analyzingRoles.value =
                roles.usesModel && roles.upcoming?.text != sentence;
            line = await roles.take(sentence, allowed);
          }
          if (line == null || !allowed()) return;
          analyzingRoles.value = false;
          await playRoles(line, roles.upcoming, allowed);
          if (active()) currentSpeaker.value = null;
        }
        if (!allowed()) return;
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
    analyzingRoles.value = false;
    if (state == TtsStateEnum.stopped) {
      _text = null;
      _clearSpeaker();
    } else if (state == TtsStateEnum.paused) {
      _replay = currentSpeaker.value?.line;
      // A speaking turn has finished analysis. Keep its privacy snapshot
      // and model recipient across a correction, but cancel in-flight work.
      if (_replay == null) _clearSpeaker();
    }
    updateTtsState(state);
    await Future.wait([stopRolePreview(), cancelPlayback()]);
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
  Future<void> dispose() {
    clearRoleContext();
    return stop();
  }
}
