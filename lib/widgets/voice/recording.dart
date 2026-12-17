import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/main.dart';
import 'package:anx_reader/page/settings_page/voice.dart';
import 'package:anx_reader/service/voice/config.dart';
import 'package:anx_reader/service/voice/speech.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:record/record.dart';

/// An inline microphone never submits, saves or sends the surrounding text.
class DictationButton extends StatefulWidget {
  const DictationButton({super.key, required this.controller, this.onChanged});
  final TextEditingController controller;
  final ValueChanged<String>? onChanged;

  @override
  State<DictationButton> createState() => _DictationButtonState();
}

void insertDictation(TextEditingController controller, String text) {
  final value = controller.value;
  final range = value.selection.isValid
      ? value.selection
      : TextSelection.collapsed(offset: value.text.length);
  controller.value = TextEditingValue(
    text: value.text.replaceRange(range.start, range.end, text),
    selection: TextSelection.collapsed(offset: range.start + text.length),
  );
}

class _DictationButtonState extends State<DictationButton> {
  bool _busy = false;

  Future<void> _record() async {
    if (_busy) return;
    _busy = true;
    final controller = widget.controller;
    try {
      final config = await VoiceConfig.load();
      if (!mounted) return;
      if (!config.configured) {
        await openVoiceSettings(context);
        return;
      }
      final result = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('语音输入'),
          scrollable: true,
          content: SizedBox(
            width: 400,
            child: RecordingPane(
              config: config,
              onCancel: () => Navigator.pop(context),
              onResult: (text, _) => Navigator.pop(context, text),
            ),
          ),
        ),
      );
      if (!mounted || result == null || controller != widget.controller) return;
      insertDictation(controller, result);
      widget.onChanged?.call(controller.text);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(const SnackBar(content: Text('无法读取语音设置，请检查本机安全存储。')));
      }
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) => !EnvVar.enableAIFeature
      ? const SizedBox.shrink()
      : IconButton(
          tooltip: '语音输入',
          onPressed: _record,
          icon: const Icon(Icons.mic_none_rounded, size: 20),
        );
}

enum _Stage { preparing, listening, recognizing, failed }

/// The user creates this widget by invoking the microphone. Its lifetime
/// bounds microphone access, pending network work and all PCM data.
class RecordingPane extends StatefulWidget {
  const RecordingPane({
    super.key,
    required this.config,
    required this.onCancel,
    required this.onResult,
    this.canAsk = false,
    this.recorder,
    this.engine,
  });
  final VoiceConfig config;
  final VoidCallback onCancel;
  final void Function(String text, bool ask) onResult;
  final bool canAsk;
  final AudioRecorder? recorder;
  final SpeechEngine? engine;

  @override
  State<RecordingPane> createState() => _RecordingPaneState();
}

class _RecordingPaneState extends State<RecordingPane>
    with WidgetsBindingObserver {
  late final _recorder = widget.recorder ?? AudioRecorder();
  late final _engine = widget.engine ?? SpeechEngine.create(widget.config);
  StreamSubscription<Uint8List>? _audio;
  StreamSubscription<RecordState>? _state;
  final _clock = Stopwatch();
  Timer? _timer;
  int _bytes = 0;
  bool _closed = false;
  String _preview = '';
  String? _error;
  _Stage _stage = _Stage.preparing;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _cancel();
    }
  }

  Future<void> _start() async {
    try {
      if (!await _recorder.hasPermission()) {
        throw const SpeechError('请在系统设置中允许阅读器使用麦克风。');
      }
      if (_closed) return;
      if (widget.recorder == null && audioHandler.playbackState.value.playing) {
        await audioHandler.pause();
      }
      if (_closed) return;
      await _engine
          .open((text) {
            if (!_closed) setState(() => _preview = text);
          }, _fail)
          .timeout(const Duration(seconds: 15));
      if (_closed) return;
      final audio = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: 1,
          streamBufferSize: 1600,
          audioInterruption: AudioInterruptionMode.pause,
          audioRouteChange: AudioRouteChangeMode.stop,
        ),
      );
      if (_closed) return;
      setState(() => _stage = _Stage.listening);
      _clock.start();
      _audio = audio.listen(
        _add,
        onError: (Object _) => _interrupted(),
        onDone: _interrupted,
      );
      _state = _recorder.onStateChanged().listen((value) {
        if (value == RecordState.pause || value == RecordState.stop) {
          _interrupted();
        }
      }, onError: (Object _) => _interrupted());
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_clock.elapsed.inSeconds >= maxSeconds) {
          _finish(false);
        } else {
          setState(() {});
        }
      });
    } on SpeechError catch (error) {
      _fail(error);
    } on TimeoutException {
      _fail(SpeechError.network);
    } catch (_) {
      _fail(const SpeechError('无法启动录音，请检查麦克风、网络和语音服务配置。'));
    }
  }

  void _interrupted() {
    if (_stage == _Stage.listening) {
      _fail(const SpeechError('录音已中断，请检查麦克风后重试。'));
    }
  }

  void _add(Uint8List chunk) {
    if (_closed || _bytes >= maxPcmBytes) return;
    final remaining = maxPcmBytes - _bytes;
    final part = chunk.length > remaining
        ? Uint8List.sublistView(chunk, 0, remaining)
        : chunk;
    try {
      _engine.add(part);
      _bytes += part.length;
      if (_bytes == maxPcmBytes) _finish(false);
    } catch (_) {
      _fail(SpeechError.network);
    }
  }

  Future<void> _finish(bool ask) async {
    if (_closed || _stage != _Stage.listening) return;
    setState(() => _stage = _Stage.recognizing);
    _timer?.cancel();
    _clock.stop();
    try {
      await _recorder.stop().timeout(const Duration(seconds: 5));
      if (_closed) return;
      if (_bytes == 0) throw SpeechError.empty;
      final text = await _engine.finish().timeout(const Duration(seconds: 45));
      if (_closed) return;
      _close();
      widget.onResult(text, ask);
    } on SpeechError catch (error) {
      _fail(error);
    } catch (_) {
      _fail(SpeechError.network);
    }
  }

  void _fail(SpeechError error) {
    if (_closed) return;
    _close();
    setState(() {
      _stage = _Stage.failed;
      _error = error.message;
    });
  }

  void _cancel() {
    _close();
    widget.onCancel();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _clock.stop();
    unawaited(_audio?.cancel());
    unawaited(_state?.cancel());
    _engine.close();
    unawaited(_releaseMicrophone());
  }

  Future<void> _releaseMicrophone() async {
    try {
      await _recorder.dispose();
      if (Platform.isIOS) {
        final session = await AudioSession.instance;
        final config = session.configuration;
        if (config != null) await session.configure(config);
      }
    } catch (_) {
      // The native device may already have gone away.
    }
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = widget.config.provider;
    final seconds = _clock.elapsed.inSeconds;
    final listening = _stage == _Stage.listening;
    final status = switch (_stage) {
      _Stage.preparing => '正在准备麦克风和语音服务…',
      _Stage.listening =>
        '正在聆听  ${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')} / 2:00',
      _Stage.recognizing => '正在识别…',
      _Stage.failed => _error!,
    };
    // Back/Escape and the assistant's close button pop the route before its
    // exit animation disposes this widget. Stop capture immediately on pop.
    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _close();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            listening ? Icons.graphic_eq : Icons.mic_none_rounded,
            color: Theme.of(context).colorScheme.primary,
            size: 36,
          ),
          const SizedBox(height: 8),
          Text(status, textAlign: TextAlign.center),
          if (_error == null) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: listening ? seconds / maxSeconds : null,
            ),
            const SizedBox(height: 12),
            Text(
              provider == SpeechProvider.doubao
                  ? '豆包实时识别，录音时会持续发送音频。'
                  : '停止后将录音发送给 DeepSeek 转文字。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (_preview.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 128),
                child: SingleChildScrollView(
                  reverse: true,
                  child: Text(_preview),
                ),
              ),
          ],
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton(
                onPressed: _cancel,
                child: Text(_error == null ? '取消' : '返回'),
              ),
              if (listening && widget.canAsk)
                TextButton(
                  onPressed: () => _finish(false),
                  child: const Text('先改文字'),
                ),
              if (listening)
                FilledButton.icon(
                  icon: const Icon(Icons.stop_rounded),
                  onPressed: () => _finish(widget.canAsk),
                  label: Text(widget.canAsk ? '说完，问 AI' : '转成文字'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
