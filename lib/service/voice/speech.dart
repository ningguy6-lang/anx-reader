import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'config.dart';
import 'doubao_file.dart';
import 'speech_transport.dart';

export 'speech_transport.dart' show SpeechError, createSpeechClient;

const sampleRate = 16000;
const maxSeconds = 120;
const maxPcmBytes = sampleRate * 2 * maxSeconds;

abstract interface class SpeechEngine {
  static SpeechEngine create(VoiceConfig config) {
    final key = config.keys[config.provider]!;
    return switch (config.provider) {
      SpeechProvider.deepseek => DeepSeekSpeech(key),
      SpeechProvider.doubao when config.realtime => DoubaoSpeech(key),
      SpeechProvider.doubao => DoubaoRecordedSpeech(
        key,
        mode: config.doubaoFileMode,
      ),
    };
  }

  Future<void> open(
    void Function(String) preview,
    void Function(SpeechError) fail,
  );
  void add(Uint8List pcm);
  Future<String> finish();
  void close();
}

/// Both batch APIs take one WAV. The recorder calls finish only after consent.
abstract class _RecordedSpeech implements SpeechEngine {
  bool _closed = false;
  final _pcm = BytesBuilder(copy: false);

  @override
  Future<void> open(
    void Function(String) preview,
    void Function(SpeechError) fail,
  ) async {}

  @override
  void add(Uint8List pcm) {
    if (_closed) return;
    if (_pcm.length + pcm.length > maxPcmBytes) {
      throw const SpeechError('单次语音最长 120 秒。');
    }
    _pcm.add(pcm);
  }

  @override
  Future<String> finish() async {
    if (_closed || _pcm.isEmpty) throw SpeechError.empty;
    return _transcribe(_wav(_pcm.takeBytes()));
  }

  Future<String> _transcribe(Uint8List wav);

  Uint8List _wav(Uint8List pcm) {
    final data = Uint8List(44 + pcm.length);
    data.setRange(0, 4, ascii.encode('RIFF'));
    data.setRange(8, 16, ascii.encode('WAVEfmt '));
    data.setRange(36, 40, ascii.encode('data'));
    ByteData.sublistView(data)
      ..setUint32(4, data.length - 8, Endian.little)
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, sampleRate, Endian.little)
      ..setUint32(28, sampleRate * 2, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(40, pcm.length, Endian.little);
    data.setRange(44, data.length, pcm);
    return data;
  }

  @override
  void close() {
    _pcm.clear();
    _closed = true;
  }
}

class DoubaoRecordedSpeech extends _RecordedSpeech {
  DoubaoRecordedSpeech(
    String key, {
    http.Client? client,
    DoubaoFileMode mode = DoubaoFileMode.standard,
  }) : _job = DoubaoFileSpeech(key, client: client, mode: mode, maxQueries: 64);

  final DoubaoFileSpeech _job;
  String? get taskId => _job.taskId;

  @override
  Future<String> _transcribe(Uint8List wav) => _job.recognizeRecording(wav);

  @override
  void close() {
    super.close();
    _job.close();
  }
}

/// DeepSeek accepts a complete PCM WAV in the multipart file field.
class DeepSeekSpeech extends _RecordedSpeech {
  DeepSeekSpeech(this._key, {http.Client? client})
    : _http = client ?? createSpeechClient();

  final String _key;
  final http.Client _http;

  @override
  Future<String> _transcribe(Uint8List wav) async {
    final request =
        http.MultipartRequest(
            'POST',
            Uri.https('api.deepseek.com', '/v1/tools/asr'),
          )
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer $_key'
          ..files.add(
            http.MultipartFile.fromBytes(
              'file',
              wav,
              filename: 'speech.wav',
              contentType: http.MediaType('audio', 'wav'),
            ),
          );
    final response = await _http.send(request);
    switch (response.statusCode) {
      case 200:
        break;
      case 401:
      case 403:
        throw SpeechError.auth;
      case 402:
        throw const SpeechError('DeepSeek 账户余额不足。');
      case 429:
        throw const SpeechError('语音请求过于频繁，请稍后再试。');
      default:
        throw SpeechError.network;
    }
    final body = jsonDecode(await response.stream.bytesToString(utf8));
    if (body case {'text': final String text} when text.trim().isNotEmpty) {
      return text.trim();
    }
    throw SpeechError.empty;
  }

  @override
  void close() {
    super.close();
    _http.close();
  }
}

typedef SpeechSocket = Future<WebSocket> Function(
  String url,
  Map<String, String> headers,
  HttpClient client,
);

/// Realtime API. Partials replace one segment. Only completed segments can
/// leave the recorder, and only after the server acknowledges session.close.
class DoubaoSpeech implements SpeechEngine {
  DoubaoSpeech(this._key, {SpeechSocket? connect})
    : _connect =
          connect ??
          ((url, headers, client) =>
              WebSocket.connect(url, headers: headers, customClient: client));

  final String _key;
  final SpeechSocket _connect;
  final _http = createSpeechHttpClient();
  final _ready = Completer<void>();
  final _done = Completer<void>();
  final _segments = <String, String>{};
  final _confirmed = <String>{};
  final _buffer = BytesBuilder(copy: false);
  WebSocket? _socket;
  bool _closing = false;
  bool _disposed = false;
  SpeechError? _error;

  @override
  Future<void> open(
    void Function(String) preview,
    void Function(SpeechError) fail,
  ) async {
    if (_disposed) throw SpeechError.network;
    final WebSocket socket;
    try {
      socket = await _connect(
        'wss://openspeech.bytedance.com/api/v3/speech-to-text/realtime',
        {'X-Api-Key': _key},
        _http,
      );
    } on WebSocketException catch (e) {
      if (e.httpStatusCode == 401 || e.httpStatusCode == 403) {
        throw SpeechError.auth;
      }
      throw SpeechError.network;
    }
    if (_disposed) {
      unawaited(socket.close());
      return;
    }
    _socket = socket;
    void abort(SpeechError error) {
      if (_disposed || _done.isCompleted) return;
      _error = error;
      _done.complete();
      if (!_ready.isCompleted) {
        _ready.complete();
      } else if (!_closing) {
        fail(error);
      }
    }

    socket.listen(
      (data) {
        if (_disposed || _done.isCompleted) return;
        try {
          final event = jsonDecode(data as String) as Map<String, dynamic>;
          final type = event['type'];
          final id = event['item_id'] as String?;
          switch (type) {
            case 'session.created':
              if (!_ready.isCompleted) _ready.complete();
            case 'input_audio_buffer.speech_started':
              _segments.putIfAbsent(id!, () => '');
            case 'conversation.item.input_audio_transcription.partial':
              if (_confirmed.contains(id)) return;
              _segments[id!] = event['partial_transcript'] as String;
              preview(_segments.values.join());
            case 'conversation.item.input_audio_transcription.completed':
              _segments[id!] = event['transcript'] as String;
              _confirmed.add(id);
              preview(_segments.values.join());
            case 'session.closed':
              if (!_closing) return abort(SpeechError.network);
              _done.complete();
            case 'error':
            case 'conversation.item.input_audio_transcription.failed':
              final code = event['error']?['code'];
              abort(switch (code) {
                'authentication_error' ||
                'authorization_error' => SpeechError.auth,
                _ => const SpeechError('豆包语音识别失败，请检查服务状态后重试。'),
              });
          }
        } catch (_) {
          abort(SpeechError.network);
        }
      },
      onError: (Object _) => abort(SpeechError.network),
      onDone: () => abort(SpeechError.network),
    );
    _send('session.create', {
      'session': {
        'type': 'transcription',
        'audio': {
          'input': {
            'format': {'type': 'pcm', 'rate': sampleRate},
            'transcription': {
              'model': 'seed-asr-realtime-2.0',
              'delay': 'medium',
            },
            'turn_detection': {
              'type': 'server_vad',
              'silence_duration_ms': 800,
            },
          },
        },
      },
    });
    await _ready.future;
    if (_error != null) throw _error!;
  }

  void _send(String type, [Map<String, Object> payload = const {}]) {
    _socket!.add(
      jsonEncode({'type': type, 'event_id': const Uuid().v4(), ...payload}),
    );
  }

  @override
  void add(Uint8List pcm) {
    if (_disposed || _closing || _done.isCompleted) return;
    const frame = sampleRate * 2 ~/ 20; // 50 ms of 16-bit mono
    _buffer.add(pcm);
    if (_buffer.length < frame) return;
    final bytes = _buffer.takeBytes();
    int offset = 0;
    while (offset + frame <= bytes.length) {
      _send('input_audio_buffer.append', {
        'audio': base64Encode(
          Uint8List.sublistView(bytes, offset, offset + frame),
        ),
      });
      offset += frame;
    }
    if (offset < bytes.length) {
      _buffer.add(Uint8List.sublistView(bytes, offset));
    }
  }

  @override
  Future<String> finish() async {
    if (_disposed || _closing || _done.isCompleted) {
      throw _error ?? SpeechError.network;
    }
    _closing = true;
    if (_buffer.isNotEmpty) {
      _send('input_audio_buffer.append', {
        'audio': base64Encode(_buffer.takeBytes()),
      });
    }
    _send('session.close');
    await _done.future;
    if (_error != null) throw _error!;
    if (_disposed ||
        _segments.entries.any(
          (e) => e.value.isNotEmpty && !_confirmed.contains(e.key),
        )) {
      throw SpeechError.network;
    }
    final text = _segments.values.join().trim();
    if (text.isEmpty) throw SpeechError.empty;
    return text;
  }

  @override
  void close() {
    if (_disposed) return;
    _disposed = true;
    _buffer.clear();
    _segments.clear();
    _confirmed.clear();
    if (!_ready.isCompleted) _ready.complete();
    if (!_done.isCompleted) _done.complete();
    unawaited(_socket?.close());
    _http.close(force: true);
  }
}
