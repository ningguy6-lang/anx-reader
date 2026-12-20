import 'dart:async';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/service/tts/online_tts.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/tts_factory.dart';
import 'package:anx_reader/service/tts/tts_audio_focus.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

class TtsHandler extends BaseAudioHandler with QueueHandler, SeekHandler {
  final TtsFactory _ttsFactory = TtsFactory();

  static final TtsHandler _instance = TtsHandler._internal();

  factory TtsHandler() {
    return _instance;
  }

  TtsHandler._internal() {
    _session = _initAudioSession();
  }

  BaseTts get tts => _ttsFactory.current;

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
    OnlineTts().readerPreview = () async =>
        valid() ? await reader.player?.ttsPrepare() : null;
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
        SmartDialog.showToast(L10n.of(context).ttsPlaybackFailed);
      }
    };
    tts.onPlaybackEnded = () {
      if (!valid()) return;
      _idle();
      _reader?.player?.ttsStop();
    };
    await tts.init(() => fetch(getCurrentText), () async {
      if (!valid()) return "";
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
    final item = MediaItem(
      id: state.chapterTitle,
      title: state.chapterTitle,
      album: state.book.title,
      artist: state.book.author,
      // Use -1 to tell system not to render a progress bar.
      duration: const Duration(milliseconds: -1),
      artUri: Uri.tryParse('file://${state.book.coverFullPath}'),
    );

    // Ensure system receives queue + active index for control center metadata.
    queue.add([item]);
    mediaItem.add(item);
  }

  @override
  Future<void> play() => _play();

  Future<void> playSection(Future<String> Function() move) async {
    await stop();
    final command = _command;
    final text = await move();
    if (command == _command && text.isNotEmpty) await _play(text);
  }

  Future<void> _play([String? start]) async {
    if (tts.isPlaying || _reader?.player == null) return;
    final command = ++_command;
    if (!await _focus.acquire() ||
        command != _command ||
        _reader?.player == null) {
      return;
    }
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
    _command++;
    _idle();
    final reader = _reader;
    await tts.stop();
    if (identical(reader, _reader)) reader?.player?.ttsStop();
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
