import 'dart:convert';

import 'package:anx_reader/models/ai_provider.dart';
import 'package:http/http.dart' as http;

import 'ai_endpoint.dart';
import 'ai_request_failure.dart';

/// Discovery is optional. No chat prompt or local data is sent.
Future<List<String>> fetchAiModels({
  required String url,
  required String apiKey,
  String? providerId,
  AiProtocol protocol = AiProtocol.openai,
  bool exact = false,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final endpoint = AiEndpoint.parse(url, protocol, exact: exact);
  final key = apiKey.trim();
  if (key.isEmpty || key == 'YOUR_API_KEY' || RegExp(r'[\r\n]').hasMatch(key)) {
    throw const FormatException('请填写有效的 API Key');
  }
  final client = http.Client();
  try {
    final request = http.Request('GET', endpoint.models)
      ..followRedirects = false
      ..headers.addAll({
        'Accept': 'application/json',
        if (protocol == AiProtocol.claude) ...{
          'x-api-key': key,
          'anthropic-version': '2023-06-01',
        } else
          'Authorization': 'Bearer $key',
      });
    final response = await client.send(request).timeout(timeout);
    if (response.statusCode != 200) {
      throw await AiRequestFailure.fromResponse(
        response,
        providerId: providerId,
        discovery: true,
      );
    }
    var size = 0;
    final raw = await utf8.decoder
        .bind(
          response.stream.map((chunk) {
            size += chunk.length;
            if (size > 4 * 1024 * 1024) {
              throw const AiRequestFailure(AiProblem.discovery);
            }
            return chunk;
          }),
        )
        .join()
        .timeout(timeout);
    final json = jsonDecode(raw) as Map;
    final models = json['data'] as List;
    final ids = <String>{};
    for (final model in models) {
      final id = model is Map ? model['id'] : model;
      if (id is String && id.trim().isNotEmpty) ids.add(id.trim());
    }
    return ids.toList()..sort();
  } catch (e) {
    final failure = AiRequestFailure.classify(e);
    if (failure.problem == AiProblem.reply ||
        failure.problem == AiProblem.unavailable) {
      throw const AiRequestFailure(AiProblem.discovery);
    }
    throw failure;
  } finally {
    client.close();
  }
}
