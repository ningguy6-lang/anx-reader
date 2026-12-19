import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

class SpeechError implements Exception {
  const SpeechError(this.message);
  final String message;
  static const auth = SpeechError('请检查语音 API Key 和服务开通状态。');
  static const network = SpeechError('语音服务连接中断，请检查网络后重试。');
  static const empty = SpeechError('没有听清，请再说一次。');
}

HttpClient createSpeechHttpClient() => HttpClient()
  ..badCertificateCallback = null
  ..connectionTimeout = const Duration(seconds: 10);

/// Voice credentials must be sent over verified TLS even when the app's
/// generic proxy is configured to accept self-signed certificates.
http.Client createSpeechClient() => IOClient(createSpeechHttpClient());
