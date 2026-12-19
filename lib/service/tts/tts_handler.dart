import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/reading_page.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/tts_factory.dart';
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
    _initAudioSession();
  }

  BaseTts get tts => _ttsFactory.current;

  Function? _getCurrentText;
  Function? _getNextText;
  Function? _getPrevText;

  Future<void> init(
    Function getCurrentText,
    Function getNextText,
    Function getPrevText,
  ) async {
    _getCurrentText = getCurrentText;
    _getNextText = getNextText;
    _getPrevText = getPrevText;
    tts.onPlaybackError = () {
      final context = epubPlayerKey.currentContext;
      if (context != null) {
        SmartDialog.showToast(L10n.of(context).ttsPlaybackFailed);
      }
    };
    tts.onPlaybackEnded = () {
      _idle();
      epubPlayerKey.currentState?.ttsStop();
    };
    await tts.init(getCurrentText, () async {
      final text = await getNextText();
      if (tts.isPlaying && text != null && text.isNotEmpty) _updateChapter();
      return text;
    }, getPrevText);
  }

  Future<void> switchTtsType(String serviceId) async {
    await stop();
    await _ttsFactory.switchTtsType(serviceId);
    if (_getCurrentText != null &&
        _getNextText != null &&
        _getPrevText != null) {
      await init(_getCurrentText!, _getNextText!, _getPrevText!);
    }
  }

  Future<void> _initAudioSession() async {
    final session = await AudioSession.instance;

    final allowMix = Prefs().allowMixWithOtherAudio;

    await session.configure(
      AudioSessionConfiguration(
        avAudioSessionCategory: AVAudioSessionCategory.playback,
        avAudioSessionCategoryOptions: allowMix
            ? AVAudioSessionCategoryOptions.mixWithOthers
            : AVAudioSessionCategoryOptions.none,
        avAudioSessionMode: AVAudioSessionMode.spokenAudio,
      ),
    );
    bool resumeOnEnd = false;
    session.interruptionEventStream.listen((event) {
      if (event.begin) {
        resumeOnEnd = tts.isPlaying;
        if (resumeOnEnd) pause();
      } else {
        if (resumeOnEnd &&
            ttsStateNotifier.value == TtsStateEnum.paused &&
            event.type != AudioInterruptionType.unknown) {
          play();
        }
        resumeOnEnd = false;
      }
    });
    session.becomingNoisyEventStream.listen((_) {
      if (tts.isPlaying) pause();
    });
  }

  int _command = 0;

  void _updateChapter() {
    final state = epubPlayerKey.currentState;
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
    if (tts.isPlaying || epubPlayerKey.currentState == null) return;
    final command = ++_command;
    final session = await AudioSession.instance;
    if (command != _command ||
        !await session.setActive(true) ||
        command != _command ||
        epubPlayerKey.currentState == null) {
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
    _command++;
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
    await tts.stop();
    epubPlayerKey.currentState?.ttsStop();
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
    await tts.prev();
  }

  Future<void> playNext() async {
    await tts.next();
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
