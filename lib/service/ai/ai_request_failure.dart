import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'ai_services.dart';

enum AiProblem {
  address,
  authentication,
  access,
  model,
  credit,
  rate,
  parameters,
  server,
  timeout,
  network,
  reply,
  budget,
  unavailable,
  discovery,
}

/// The server may echo a prompt, URL, or credential in its body or headers.
/// Only propagate an HTTP status and recognized public error codes.
class AiRequestFailure implements Exception {
  const AiRequestFailure(this.problem, {this.status, this.code});
  final AiProblem problem;
  final int? status;
  final String? code;

  static AiRequestFailure classify(Object error) {
    if (error is AiRequestFailure) return error;
    if (error is StateError && error.message == '已达本次请求预算') {
      return const AiRequestFailure(AiProblem.budget);
    }
    if (error is TimeoutException) {
      return const AiRequestFailure(AiProblem.timeout);
    }
    if (error is SocketException ||
        error is HandshakeException ||
        error is http.ClientException) {
      return const AiRequestFailure(AiProblem.network);
    }
    if (error is TypeError || error is FormatException) {
      return const AiRequestFailure(AiProblem.reply);
    }
    return const AiRequestFailure(AiProblem.unavailable);
  }

  // https://docs.bigmodel.cn/cn/api/api-code
  static AiProblem? _zhipuCode(String? code) => switch (code) {
    '1000' || '1001' || '1003' || '1005' => AiProblem.authentication,
    '1113' ||
    '1308' ||
    '1309' ||
    '1310' ||
    '1314' ||
    '1316' ||
    '1317' ||
    '1318' ||
    '1319' ||
    '1320' ||
    '1321' => AiProblem.credit,
    '1211' => AiProblem.model,
    '1212' || '1221' || '1222' => AiProblem.address,
    '1210' || '1213' || '1214' || '1215' || '1261' => AiProblem.parameters,
    '1220' || '1311' || '1315' => AiProblem.access,
    '1302' || '1305' || '1313' => AiProblem.rate,
    '1200' || '1230' || '1234' => AiProblem.server,
    _ => null,
  };

  static Future<AiRequestFailure> fromResponse(
    http.StreamedResponse response, {
    String? providerId,
    bool discovery = false,
  }) async {
    final status = response.statusCode;
    String? code;
    try {
      final bytes = <int>[];
      final reader = StreamIterator(response.stream);
      try {
        Future<void> read() async {
          while (await reader.moveNext()) {
            final chunk = reader.current;
            if (bytes.length + chunk.length > 16384) break;
            bytes.addAll(chunk);
          }
        }

        await read().timeout(const Duration(seconds: 2));
      } finally {
        await reader.cancel();
      }
      final data = jsonDecode(utf8.decode(bytes));
      final error = data is Map ? data['error'] : null;
      if (error is Map) code = error['code']?.toString();
    } catch (_) {
      // Fall back to the status for HTML, invalid JSON or an interrupted body.
    }
    return fromStatus(
      status,
      code: code,
      providerId: providerId,
      discovery: discovery,
    );
  }

  static AiRequestFailure fromStatus(
    int? status, {
    String? code,
    String? providerId,
    bool discovery = false,
  }) {
    final known = providerId == zhipuPreset.id ? _zhipuCode(code) : null;
    if (known != null) {
      return AiRequestFailure(
        discovery && known == AiProblem.address ? AiProblem.discovery : known,
        status: status,
        code: code,
      );
    }
    final problem = switch (code) {
      'model_not_found' || 'invalid_model' => AiProblem.model,
      'invalid_api_key' => AiProblem.authentication,
      'insufficient_quota' || 'billing_hard_limit_reached' => AiProblem.credit,
      'rate_limit_exceeded' || 'too_many_requests' => AiProblem.rate,
      'unavailable' => AiProblem.server,
      _ => switch (status ?? 0) {
        401 => AiProblem.authentication,
        402 => AiProblem.credit,
        403 => AiProblem.access,
        404 || 405 when discovery => AiProblem.discovery,
        404 || 405 || 410 || (>= 300 && < 400) => AiProblem.address,
        408 || 504 => AiProblem.timeout,
        429 => AiProblem.rate,
        >= 500 => AiProblem.server,
        _ => AiProblem.parameters,
      },
    };
    const publicCodes = {
      'unsupported_parameter',
      'unsupported_value',
      'unsupported_model',
      'unsupported_feature',
      'web_search_not_supported',
      'invalid_request_error',
      'invalid_tool',
      'invalid_input',
      'max_uses_exceeded',
      'query_too_long',
      'too_many_requests',
      'unavailable',
      'model_not_found',
    };
    return AiRequestFailure(
      problem,
      status: status,
      code: publicCodes.contains(code) ? code : null,
    );
  }

  String get details =>
      [if (status != null) 'HTTP $status', if (code != null) code].join(' · ');

  @override
  String toString() => details.isEmpty ? 'AI · ${problem.name}' : details;
}
