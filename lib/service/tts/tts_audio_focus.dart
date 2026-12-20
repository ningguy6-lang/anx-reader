import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:audio_session/audio_session.dart';

/// A transient interruption may resume only the playback it paused.
/// User controls, disconnection and session changes revoke that permission.
class TtsAudioFocus {
  TtsAudioFocus({
    required this.state,
    required this.setActive,
    required this.pauseForInterruption,
    required this.resume,
    this.ios = false,
  });

  final TtsStateEnum Function() state;
  final Future<bool> Function(bool) setActive;
  final Future<void> Function() pauseForInterruption;
  final Future<void> Function() resume;
  final bool ios;

  Future<bool> _pending = Future.value(false);
  Future<void>? _interrupted;
  int _generation = 0;

  // Serialize native calls. A release during a pending request must run after
  // that request, and before a subsequent explicit Play.
  Future<bool> _change(bool active) {
    return _pending = _pending.then((held) async {
      if (active == held) return held;
      try {
        return await setActive(active) && active;
      } catch (_) {
        return false;
      }
    });
  }

  Future<bool> acquire() async {
    _interrupted = null;
    final token = ++_generation;
    return await _change(true) && token == _generation;
  }

  Future<void> release() async {
    _generation++;
    _interrupted = null;
    await _change(false);
  }

  Future<void> handle(AudioInterruptionEvent event) async {
    // iOS reports an unknown beginning and gives the resume decision on
    // the end event. Android uses unknown for permanent focus loss.
    if (event.type == AudioInterruptionType.unknown && !(ios && event.begin)) {
      await Future.wait([
        if (state() == TtsStateEnum.playing) pauseForInterruption(),
        release(),
      ]);
      return;
    }
    if (event.begin) {
      if (state() == TtsStateEnum.playing && _interrupted == null) {
        _interrupted = pauseForInterruption();
        if (ios) _pending = Future.value(false);
        await _interrupted;
      }
      return;
    }
    final paused = _interrupted;
    if (paused == null) return;
    final token = _generation;
    await paused;
    if (token != _generation || _interrupted != paused) return;
    _interrupted = null;
    if (state() == TtsStateEnum.paused) await resume();
  }
}
