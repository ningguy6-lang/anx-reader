import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:uuid/uuid.dart';

import 'config.dart';
import 'speech_transport.dart';

enum FileSpeechStatus {
  submitting('正在提交链接…'),
  queued('任务排队中…'),
  processing('豆包正在识别…'),
  querying('正在查询结果…'),
  uploading('正在发送音频…');

  const FileSpeechStatus(this.label);
  final String label;
}

const _user = {'uid': '豆包语音'};
const _standard = 'volc.seedasr.auc';
const _flash = 'volc.bigasr.auc_turbo';
const _success = '20000000';
const _busy = '55000031';
const _busyError = SpeechError('豆包服务繁忙，请稍后再试。');
const _audioError = SpeechError('请选择 MP3、WAV 或 OGG（Opus）音频文件。');
const _tooLarge = SpeechError('文件过大，请缩小音频或改用音频链接。');
const _empty = SpeechError('没有识别到人声，请检查录音内容。');
const _invalid = SpeechError('未收到有效识别结果，请检查任务状态。');
const _stopped = SpeechError('已停止识别。');

Uri _endpoint(String action) =>
    Uri.https('openspeech.bytedance.com', '/api/v3/auc/bigmodel/$action');

/// Standard AUC submits once and then queries the same task. Direct audio
/// never goes through a URL proxy or falls back to another paid resource.
class DoubaoFileSpeech {
  DoubaoFileSpeech(
    this._key, {
    http.Client? client,
    this.mode = DoubaoFileMode.standard,
    this.onStatus,
    this.maxQueries = 24,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _http = client ?? createSpeechClient();

  static const extensions = ['mp3', 'wav', 'ogg'];
  static const maxFileBytes = 100 * 1024 * 1024;
  final String _key;
  final DoubaoFileMode mode;
  final http.Client _http;
  final int maxQueries;
  final Duration requestTimeout;
  final void Function(FileSpeechStatus)? onStatus;
  final _closed = Completer<void>();
  Timer? _timer;
  bool _started = false;
  String? _taskId;
  String? get taskId => _taskId;

  static String? linkError(String input) {
    final text = input.trim();
    final uri = Uri.tryParse(text);
    if (uri == null ||
        !const {'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        RegExp(r'[\s\\\x00-\x1f]').hasMatch(text)) {
      return '请输入豆包可访问的 HTTP 或 HTTPS 音频直链。';
    }
    final host = uri.host.toLowerCase();
    final ip = InternetAddress.tryParse(host);
    if (host == 'localhost' ||
        host.endsWith('.localhost') ||
        ip?.isLoopback == true ||
        ip?.isLinkLocal == true) {
      return '豆包无法读取本机地址，请选择本机文件。';
    }
    return null;
  }

  static bool validId(String id) =>
      RegExp(r'^[A-Za-z0-9_.-]{1,128}$').hasMatch(id);

  Future<String> recognizeLink(String link) => _run(() async {
    final text = link.trim();
    final error = linkError(text);
    if (error != null) throw SpeechError(error);
    final id = _taskId = const Uuid().v4();
    onStatus?.call(FileSpeechStatus.submitting);
    final ext = path.url.extension(Uri.parse(text).path).toLowerCase();
    // Preserve the exact signed URL. Let the server inspect sample rate,
    // channel count and bit depth instead of assuming all recordings are mono.
    final submit = _jsonRequest('submit', {
      'user': _user,
      'audio': {
        'url': text,
        if (ext.isNotEmpty && extensions.contains(ext.substring(1))) ...{
          'format': ext.substring(1),
          'codec': ext == '.ogg' ? 'opus' : 'raw',
        },
      },
      'request': {
        'model_name': 'bigmodel',
        'enable_itn': true,
        'enable_punc': false,
        'enable_ddc': false,
        'enable_speaker_info': false,
        'enable_channel_split': false,
        'show_utterances': false,
        'vad_segment': false,
        'sensitive_words_filter': '',
      },
    });
    final reply = await _send(submit, id, _standard);
    return _poll(id, logId: reply.logId);
  });

  /// Resume only queries. Never re-submit the recording on timeout or errors.
  Future<String> query(String taskId) => _run(() async {
    final id = taskId.trim();
    if (!validId(id)) throw const SpeechError('请输入有效的标准版任务 ID。');
    _taskId = id;
    onStatus?.call(FileSpeechStatus.querying);
    return _poll(id);
  });

  // A short dictation usually finishes much sooner than an imported file.
  Duration _delay(int attempt, double? recordingSeconds, Duration elapsed) {
    if (recordingSeconds == null) {
      const intervals = [0, 2, 4, 8, 15, 30];
      return Duration(
        seconds: intervals[attempt.clamp(0, intervals.length - 1)],
      );
    }
    if (attempt == 0) {
      return Duration(
        milliseconds: (150 + 25 * recordingSeconds).round().clamp(150, 850),
      );
    }
    if (recordingSeconds > 60) {
      return Duration(
        milliseconds: attempt == 1
            ? 500
            : (elapsed.inSeconds < 15 ? 1000 : 1500),
      );
    }
    final steps = recordingSeconds <= 15
        ? const [80, 150, 250, 400]
        : const [200, 300];
    return Duration(
      milliseconds: attempt <= steps.length
          ? steps[attempt - 1]
          : (elapsed.inSeconds < 5 ? 500 : 1000),
    );
  }

  Future<String> _poll(
    String id, {
    String? logId,
    double? recordingSeconds,
  }) async {
    final clock = Stopwatch()..start();
    int busyCount = 0;
    bool busy = false;
    for (var attempt = 0; attempt < maxQueries; attempt++) {
      _checkOpen();
      final delay = busy
          ? const Duration(milliseconds: 400)
          : _delay(attempt, recordingSeconds, clock.elapsed);
      if (delay > Duration.zero) {
        final wait = Completer<void>();
        _timer = Timer(delay, wait.complete);
        await Future.any([wait.future, _closed.future]);
      }
      final reply = await _send(
        _jsonRequest('query', const {}),
        id,
        _standard,
        query: true,
        logId: logId,
      );
      if (reply.code == _success) {
        try {
          return _transcript(reply.body);
        } on SpeechError catch (error) {
          if (error == _empty) _taskId = null;
          rethrow;
        }
      }
      busy = reply.code == _busy;
      if (busy && ++busyCount > 3) throw _busyError;
      onStatus?.call(
        reply.code == '20000002'
            ? FileSpeechStatus.queued
            : FileSpeechStatus.processing,
      );
    }
    throw const SpeechError('已暂停自动查询，可用原任务 ID 继续查询。');
  }

  Future<String> recognizeFile(File file) => _run(() async {
    final ext = path.extension(file.path).toLowerCase();
    if (ext.isEmpty || !extensions.contains(ext.substring(1))) {
      throw _audioError;
    }
    final stat = await file.stat();
    _checkOpen();
    if (stat.type != FileSystemEntityType.file) {
      throw const SpeechError('文件不可读取，请重新选择。');
    }
    if (stat.size == 0) throw const SpeechError('音频文件为空。');
    if (stat.size > maxFileBytes) throw _tooLarge;
    return _recognizeInline(
      file.openRead(0, stat.size),
      stat.size,
      ext.substring(1),
    );
  });

  /// The microphone already supplied the samples. Never stage a file or URL.
  Future<String> recognizeRecording(Uint8List wav) => _run(() async {
    if (wav.length > maxFileBytes) throw _tooLarge;
    // Only called with the recorder's 44-byte PCM WAV header.
    if (wav.length <= 44 ||
        Uint8List.sublistView(wav, 44).every((sample) => sample == 0)) {
      throw SpeechError.empty;
    }
    final bytesPerSecond = ByteData.sublistView(wav)
        .getUint32(28, Endian.little);
    if (bytesPerSecond == 0) throw _audioError;
    const chunkSize = 64 * 1024;
    final chunks = Stream<List<int>>.fromIterable(
      Iterable.generate((wav.length + chunkSize - 1) ~/ chunkSize, (index) {
        final start = index * chunkSize;
        return Uint8List.sublistView(
          wav,
          start,
          (start + chunkSize).clamp(0, wav.length),
        );
      }),
    );
    return _recognizeInline(
      chunks,
      wav.length,
      'wav',
      recordingSeconds: (wav.length - 44) / bytesPerSecond,
    );
  });

  Future<String> _recognizeInline(
    Stream<List<int>> source,
    int size,
    String format, {
    double? recordingSeconds,
  }) async {
    final flash = mode == DoubaoFileMode.flash;
    final id = const Uuid().v4();
    if (!flash) _taskId = id;
    onStatus?.call(FileSpeechStatus.uploading);
    final reply = await _send(
      _InlineAudioRequest(
        source,
        size,
        _checkOpen,
        format: format,
        flash: flash,
      ),
      id,
      flash ? _flash : _standard,
    );
    if (flash) return _transcript(reply.body);
    onStatus?.call(FileSpeechStatus.querying);
    return _poll(id, logId: reply.logId, recordingSeconds: recordingSeconds);
  }

  Future<String> _run(Future<String> Function() operation) async {
    if (_started || _closed.isCompleted) throw _stopped;
    _started = true;
    try {
      if (!VoiceConfig.validKey(_key)) throw SpeechError.auth;
      final result = await Future.any<String>([
        operation(),
        _closed.future.then<String>((_) => throw _stopped),
      ]);
      _checkOpen();
      return result;
    } on SpeechError {
      rethrow;
    } on FileSystemException {
      throw const SpeechError('读取音频失败，请重新选择文件。');
    } on FormatException {
      throw _invalid;
    } on TimeoutException {
      throw const SpeechError('豆包响应超时，请稍后再试。');
    } catch (_) {
      throw SpeechError.network;
    } finally {
      close();
    }
  }

  void close() {
    if (_closed.isCompleted) return;
    _closed.complete();
    _timer?.cancel();
    _http.close();
  }

  void _checkOpen() {
    if (_closed.isCompleted) throw _stopped;
  }

  http.Request _jsonRequest(String action, Map<String, Object> body) =>
      http.Request('POST', _endpoint(action))
        ..bodyBytes = utf8.encode(jsonEncode(body));

  Future<({String code, String body, String? logId})> _send(
    http.BaseRequest request,
    String id,
    String resource, {
    bool query = false,
    String? logId,
  }) async {
    _checkOpen();
    request.followRedirects = false;
    request.headers.addAll({
      'Content-Type': 'application/json',
      'X-Api-Key': _key,
      'X-Api-Resource-Id': resource,
      'X-Api-Request-Id': id,
      if (!query) 'X-Api-Sequence': '-1',
      if (query && logId != null) 'X-Tt-Logid': logId,
    });
    final response = await _exchange(request).timeout(
      request is _InlineAudioRequest
          ? const Duration(minutes: 10)
          : requestTimeout,
    );
    _checkOpen();
    final code = response.headers['x-api-status-code']?.trim();
    final status = response.statusCode;
    if (status == 401 ||
        status == 403 ||
        const {'45000000', '45000010', '45000011', '45000030'}.contains(code)) {
      if (!query) _taskId = null;
      throw SpeechError(
        resource == _flash
            ? '请检查豆包 API Key，并确认已开通录音文件识别极速版。'
            : '请检查豆包 API Key，并确认已开通录音文件识别标准版 2.0。',
      );
    }
    if (status < 200 ||
        status >= 300 ||
        code == null ||
        (code != _success &&
            !(query && const {'20000001', '20000002', _busy}.contains(code)))) {
      // Keep the ID if submission may have reached the server, so a network
      // failure can be recovered by query alone.
      if (const {
            '20000003',
            '45000002',
            '55001010',
            '55001011',
          }.contains(code) ||
          (!query &&
              ((status >= 400 && status < 500) ||
                  code?.startsWith('45') == true))) {
        _taskId = null;
      }
      if (status == 429) throw const SpeechError('请求频繁，请稍后再试。');
      if (status == 413) throw _tooLarge;
      if (request is _InlineAudioRequest &&
          resource == _standard &&
          (code == '45000001' ||
              code == '45000006' ||
              (status == 400 && code == null))) {
        throw const SpeechError('标准版未接收音频，请检查文件格式和账号是否支持直传。已开通极速版的用户可手动切换。');
      }
      throw switch (code) {
        '20000003' || '45000002' => _empty,
        '45000001' => SpeechError(
          query ? '请检查任务 ID 和豆包账号。' : '请求无效，请检查音频或任务是否已提交。',
        ),
        '45000006' => const SpeechError('豆包无法下载音频，请检查链接权限或有效期。'),
        '45000130' || '45000132' => SpeechError(
          resource == _flash
              ? '请检查音频大小和时长，极速版最多支持 100 MB、2 小时。'
              : '请检查音频大小和时长，标准版最多支持 512 MB、5 小时。',
        ),
        '45000151' => _audioError,
        '45000131' => const SpeechError('提交音频的总时长已达限额，请稍后再试。'),
        _busy => _busyError,
        '55001010' || '55001011' => const SpeechError('任务处理超时，豆包已停止任务。'),
        _ => const SpeechError('豆包文件识别失败，请检查服务和任务状态。'),
      };
    }
    final trace = response.headers['x-tt-logid']?.trim();
    return (
      code: code,
      body: response.body,
      logId: trace != null && validId(trace) ? trace : null,
    );
  }

  Future<({int statusCode, Map<String, String> headers, String body})>
  _exchange(http.BaseRequest request) async {
    final response = await _http.send(request);
    _checkOpen();
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      _checkOpen();
      if (bytes.length + chunk.length > 16 * 1024 * 1024) throw _invalid;
      bytes.add(chunk);
    }
    return (
      statusCode: response.statusCode,
      headers: {
        for (final e in response.headers.entries) e.key.toLowerCase(): e.value,
      },
      body: utf8.decode(bytes.takeBytes(), allowMalformed: true),
    );
  }

  String _transcript(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map) throw _invalid;
    final result = decoded['result'];
    String extract(dynamic part) {
      if (part is! Map) throw _invalid;
      final text = part['text'];
      if (text is String && text.trim().isNotEmpty) return text.trim();
      final utterances = part['utterances'];
      if (utterances is List) {
        return utterances
            .whereType<Map>()
            .map((u) => u['text'])
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .join('\n');
      }
      return '';
    }

    final text = result is List
        ? result.map(extract).where((s) => s.isNotEmpty).join('\n')
        : extract(result);
    if (text.isEmpty) throw _empty;
    return text;
  }
}

/// Encode incrementally with backpressure. No full-file buffer or temporary
/// Base64 copy. The length includes padding only once at the very end.
class _InlineAudioRequest extends http.BaseRequest {
  _InlineAudioRequest(
    this.source,
    int size,
    this.check, {
    required String format,
    required bool flash,
  }) : super('POST', _endpoint(flash ? 'recognize/flash' : 'submit')) {
    final options = {
      'model_name': 'bigmodel',
      if (!flash) ...{
        'enable_itn': true,
        'enable_punc': true,
        'enable_ddc': true,
        'show_utterances': false,
      },
    };
    _prefix = utf8.encode(
      '{"user":${jsonEncode(_user)},"request":${jsonEncode(options)},"audio":{'
      '${flash ? '' : '"format":${jsonEncode(format)},'}'
      '${!flash && format == 'ogg' ? '"codec":"opus",' : ''}'
      '"data":"',
    );
    contentLength = _prefix.length + 4 * ((size + 2) ~/ 3) + _suffix.length;
  }
  final Stream<List<int>> source;
  final void Function() check;
  late final List<int> _prefix;
  static final _suffix = ascii.encode('"}}');

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_body());
  }

  Stream<List<int>> _body() async* {
    check();
    yield _prefix;
    await for (final chunk in source.transform(base64.encoder)) {
      check();
      yield ascii.encode(chunk);
    }
    check();
    yield _suffix;
  }
}
