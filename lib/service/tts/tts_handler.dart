import 'package:anx_reader/service/local_library/files.dart';

import 'dart:async';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/tts/online_tts.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/narration_tts.dart';
import 'package:anx_reader/service/tts/tts_factory.dart';
import 'package:anx_reader/service/tts/tts_role_book.dart';
import 'package:anx_reader/service/tts/tts_audio_focus.dart';
import 'package:anx_reader/service/tts/tts_sleep_timer.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

class TtsHandler extends BaseAudioHandler with QueueHandler, SeekHandler {
  final TtsFactory _ttsFactory = TtsFactory();

  static final TtsHandler _instance = TtsHandler._internal();

  factory TtsHandler() {
    return _instance;
  }

  TtsHandler._internal() {
    _session = _initAudioSession();
    if (Platform.isMacOS) {
      playbackState
          .map((state) => state.playing)
          .distinct()
          .listen(_keepMacAwake);
    }
  }

  NarrationTts get tts => _ttsFactory.current;
  late final sleepTimer = TtsSleepTimer(stop);

  Future<void> _keepMacAwake(bool playing) async {
    try {
      await const MethodChannel('anx/tts')
          .invokeMethod<void>('playing', playing);
    } on MissingPluginException {
      // A host without power management can still play audio.
    }
  }

  Future<String> Function()? _getCurrentText;
  Future<String> Function()? _getNextText;
  Future<String> Function()? _getPrevText;

  ReaderHandle? _reader;
  void detach(ReaderHandle reader) {
    if (!identical(_reader, reader)) return;
    reader.player?.ttsStop();
    _reader = null;
    _getCurrentText = _getNextText = _getPrevText = null;
    OnlineTts().readerPreview = null;
    tts.clearRoleContext();
    unawaited(stop());
  }

  Future<void> init(
    Future<String> Function() getCurrentText,
    Future<String> Function() getNextText,
    Future<String> Function() getPrevText, {
    required ReaderHandle reader,
  }) async {
    if (!reader.active) return;
    _reader = reader;
    final current = reader.capture();
    bool valid() => identical(reader, _reader) && current();
    final bookKey = reader.privacyKey;
    tts.narrationBookKey = bookKey;
    tts.roleBook = bookKey == null
        ? null
        : TtsRoleBook(reader.bookId, bookKey, tts.backend.serviceId);
    tts.canContinue = () => valid() && !sleepTimer.expireIfDue();
    tts.rolePreview = () async =>
        valid() ? await reader.player?.ttsRolePreview() ?? const [] : const [];
    tts.rolePositions = () =>
        valid() ? reader.player?.ttsRolePositions ?? const [] : const [];
    tts.onRoleFallback = () {
      if (!valid()) return;
      final context = reader.player?.context;
      if (context != null) {
        SmartDialog.showToast(L10n.of(context).ttsRoleFallback);
      }
    };
    OnlineTts().readerPreview = () async => valid() && !sleepTimer.expireIfDue()
        ? await reader.player?.ttsPrepare()
        : null;
    Future<String> fetch(Future<String> Function() get) async {
      if (!valid()) return '';
      final text = await get();
      return valid() ? text : '';
    }

    _getCurrentText = getCurrentText;
    _getNextText = getNextText;
    _getPrevText = getPrevText;
    tts.onPlaybackError = () {
      if (!valid()) return;
      final context = reader.player?.context;
      if (context != null) {
        final l = L10n.of(context);
        SmartDialog.showToast(
          (tts is OnlineTts ||
                      Prefs().ttsRoleMode(Prefs().ttsService) ==
                          TtsRoleMode.assisted) &&
                  !Prefs().aiPrivacy.permits(
                    AiData.bookText,
                    tts.narrationBookKey,
                    AiExtra.narration,
                  )
              ? l.privacyBlocked(AiData.bookText)
              : l.ttsPlaybackFailed,
        );
      }
    };
    tts.onPlaybackEnded = () {
      if (!valid()) return;
      _idle();
      _reader?.player?.ttsStop();
    };
    await tts.init(() => fetch(getCurrentText), () async {
      if (!valid() || sleepTimer.expireIfDue()) return "";
      final text = await getNextText();
      if (!valid()) return "";
      if (tts.isPlaying && text.isNotEmpty) _updateChapter();
      return text;
    }, () => fetch(getPrevText));
  }

  Future<void> switchTtsType(String serviceId) async {
    await stop();
    await _ttsFactory.switchTtsType(serviceId);
    if (_getCurrentText != null &&
        _getNextText != null &&
        _getPrevText != null) {
      final reader = _reader;
      if (reader != null) {
        await init(
          _getCurrentText!,
          _getNextText!,
          _getPrevText!,
          reader: reader,
        );
      }
    }
  }

  late final Future<AudioSession> _session;
  late final _focus = TtsAudioFocus(
    ios: Platform.isIOS,
    state: () => ttsStateNotifier.value,
    setActive: (active) async => (await _session).setActive(active),
    pauseForInterruption: _pause,
    resume: play,
  );

  Future<AudioSession> _initAudioSession() async {
    final session = await AudioSession.instance;

    final allowMix = Prefs().allowMixWithOtherAudio;

    await session.configure(
      const AudioSessionConfiguration.speech().copyWith(
        avAudioSessionCategoryOptions: allowMix
            ? AVAudioSessionCategoryOptions.mixWithOthers
            : AVAudioSessionCategoryOptions.none,
      ),
    );
    session.interruptionEventStream.listen(_focus.handle);
    session.becomingNoisyEventStream.listen((_) {
      if (ttsStateNotifier.value != TtsStateEnum.stopped) pause();
    });
    return session;
  }

  int _command = 0;

  void _updateChapter() {
    final state = _reader?.player;
    if (state == null ||
        (mediaItem.value?.title == state.chapterTitle &&
            mediaItem.value?.album == state.book.title)) {
      return;
    }
    final cover = File(state.book.coverFullPath);
    final item = MediaItem(
      id: state.chapterTitle,
      title: state.chapterTitle,
      album: state.book.title,
      artist: state.book.author,
      // Use -1 to tell system not to render a progress bar.
      duration: const Duration(milliseconds: -1),
      artUri: !cover.protectedContent && cover.existsSync() ? cover.uri : null,
    );

    // Ensure system receives queue + active index for control center metadata.
    queue.add([item]);
    mediaItem.add(item);
  }

  @override
  Future<void> play() => _play();

  Future<void> chooseSpeaker(
    TtsSpeaking turn,
    Future<String?> Function(List<TtsSpeakerChoice>) choose,
  ) async {
    final engine = tts;
    final reader = _reader;
    if (reader == null || !identical(engine.currentSpeaker.value, turn)) return;
    final valid = reader.capture();
    final playing = engine.isPlaying;
    final command = _command + (playing ? 1 : 0);
    bool current() =>
        command == _command &&
        identical(_reader, reader) &&
        valid() &&
        identical(tts, engine) &&
        !sleepTimer.expireIfDue();
    if (playing) await pause();
    if (!current() || !identical(engine.currentSpeaker.value, turn)) return;
    final name = await choose(engine.speakers);
    if (!current() || !identical(engine.currentSpeaker.value, turn)) return;
    if (name == null) {
      if (playing) await _play();
      return;
    }
    if (await engine.correctSpeaker(turn, name) && current()) await _play();
  }

  Future<void> playSection(Future<String> Function() move) async {
    if (sleepTimer.expireIfDue()) return;
    // A skip is part of the same session. Keep audio focus, the Android
    // foreground service and the sleep deadline while moving the cursor.
    final command = ++_command;
    try {
      await tts.stop();
      if (command != _command) return;
      final text = await move();
      if (command != _command) return;
      if (text.isEmpty) {
        _idle();
        _reader?.player?.ttsStop();
      } else {
        await _play(text);
      }
    } catch (_) {
      if (command == _command) {
        _idle();
        _reader?.player?.ttsStop();
        tts.onPlaybackError?.call();
      }
    }
  }

  Future<void> _play([String? start]) async {
    if (sleepTimer.expireIfDue() || tts.isPlaying || _reader?.player == null) {
      return;
    }
    final command = ++_command;
    final granted = await _focus.acquire();
    if (command != _command || sleepTimer.expireIfDue()) return;
    if (!granted || _reader?.player == null) {
      _idle();
      return;
    }
    _reader?.page?.releaseScreen();
    _updateChapter();
    playbackState.add(
      playbackState.value.copyWith(
        controls: [
          MediaControl.skipToPrevious,
          MediaControl.pause,
          MediaControl.stop,
          MediaControl.skipToNext,
        ],
        processingState: AudioProcessingState.ready,
        playing: true,
        queueIndex: 0,
        updatePosition: Duration.zero,
        bufferedPosition: Duration.zero,
      ),
    );
    if (tts.ttsStateNotifier.value == TtsStateEnum.paused) {
      unawaited(tts.resume());
    } else {
      unawaited(tts.speak(content: start));
    }
  }

  @override
  Future<void> pause() async {
    await Future.wait([_focus.release(), _pause()]);
  }

  Future<void> _pause() async {
    _command++;
    if (!tts.isPlaying && !playbackState.value.playing) return;
    playbackState.add(
      playbackState.value.copyWith(
        controls: [MediaControl.play, MediaControl.stop],
        queueIndex: queue.value.isNotEmpty ? 0 : null,
        processingState: AudioProcessingState.ready,
        playing: false,
      ),
    );

    await tts.pause();
  }

  void _idle() {
    sleepTimer.cancel();
    unawaited(_focus.release());
    playbackState.add(
      playbackState.value.copyWith(
        controls: [],
        queueIndex: null,
        processingState: AudioProcessingState.idle,
        playing: false,
      ),
    );
  }

  @override
  Future<void> stop() async {
    final command = ++_command;
    _idle();
    final reader = _reader;
    await tts.stop();
    if (command == _command && identical(reader, _reader)) {
      reader?.player?.ttsStop();
    }
  }

  @override
  Future<void> skipToNext() async {
    await playNext();
  }

  @override
  Future<void> skipToPrevious() async {
    await playPrevious();
  }

  Future<void> playPrevious() async {
    final previous = _getPrevText;
    if (previous != null) await playSection(previous);
  }

  Future<void> playNext() async {
    final next = _getNextText;
    if (next != null) await playSection(next);
  }

  ValueNotifier<TtsStateEnum> get ttsStateNotifier => tts.ttsStateNotifier;

  bool get isPlaying => tts.isPlaying;

  set volume(double volume) {
    tts.volume = volume;
  }

  double get volume => tts.volume;

  set pitch(double pitch) {
    tts.pitch = pitch;
  }

  double get pitch => tts.pitch;

  set rate(double rate) {
    tts.rate = rate;
  }

  double get rate => tts.rate;
}
