import 'dart:async';

import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/tts_audio_focus.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final loss = AudioInterruptionEvent(true, AudioInterruptionType.pause);
  final gain = AudioInterruptionEvent(false, AudioInterruptionType.pause);
  final permanent = AudioInterruptionEvent(true, AudioInterruptionType.unknown);
  late TtsAudioFocus focus;
  late TtsStateEnum state;
  late List<bool> changes;
  late int resumes;
  Completer<void>? pausing;

  setUp(() async {
    changes = [];
    resumes = 0;
    state = TtsStateEnum.playing;
    pausing = null;
    focus = TtsAudioFocus(
      state: () => state,
      setActive: (active) async {
        changes.add(active);
        return true;
      },
      pauseForInterruption: () async {
        state = TtsStateEnum.paused;
        await pausing?.future;
      },
      resume: () async {
        if (await focus.acquire()) {
          resumes++;
          state = TtsStateEnum.playing;
        }
      },
    );
    expect(await focus.acquire(), isTrue);
  });

  test(
    'repeated chat focus switches cannot wake a manually paused reader',
    () async {
      state = TtsStateEnum.paused;
      await focus.release();
      for (var i = 0; i < 10; i++) {
        await focus.handle(gain);
        await focus.handle(loss);
        await focus.handle(gain);
        await focus.handle(
          AudioInterruptionEvent(true, AudioInterruptionType.duck),
        );
        await focus.handle(
          AudioInterruptionEvent(false, AudioInterruptionType.duck),
        );
      }
      expect(resumes, 0);
      expect(changes, [true, false]);
      expect(state, TtsStateEnum.paused);
      expect(await focus.acquire(), isTrue);
      expect(changes.last, true);
    },
  );

  test('a genuine transient interruption resumes exactly once', () async {
    await focus.handle(loss);
    await focus.handle(loss);
    expect(state, TtsStateEnum.paused);
    await Future.wait([focus.handle(gain), focus.handle(gain)]);
    expect(resumes, 1);
    expect(state, TtsStateEnum.playing);
  });

  test(
    'pressing pause during an interruption or unplugging revokes resume',
    () async {
      await focus.handle(loss);
      await focus.release();
      await focus.handle(gain);
      expect(resumes, 0);
      expect(state, TtsStateEnum.paused);
      expect(changes, [true, false]);
    },
  );

  test('late native completion cannot defeat pause or stop', () async {
    pausing = Completer();
    final begin = focus.handle(loss);
    final end = focus.handle(gain);
    await focus.release();
    state = TtsStateEnum.stopped;
    pausing!.complete();
    await Future.wait([begin, end]);
    expect(resumes, 0);
    expect(state, TtsStateEnum.stopped);
  });

  test('permanent loss cancels an earlier interruption', () async {
    await focus.handle(loss);
    await focus.handle(permanent);
    await focus.handle(gain);
    expect(resumes, 0);
    expect(changes, [true, false]);
  });

  test(
    'an activation that finishes after pause releases native focus',
    () async {
      final granted = Completer<bool>();
      final calls = <bool>[];
      final pending = TtsAudioFocus(
        state: () => TtsStateEnum.paused,
        setActive: (active) async {
          calls.add(active);
          return active ? await granted.future : true;
        },
        pauseForInterruption: () async {},
        resume: () async => fail('unexpected playback'),
      );
      final acquiring = pending.acquire();
      await Future<void>.delayed(Duration.zero);
      final releasing = pending.release();
      granted.complete(true);
      expect(await acquiring, isFalse);
      await releasing;
      expect(calls, [true, false]);
    },
  );
}
