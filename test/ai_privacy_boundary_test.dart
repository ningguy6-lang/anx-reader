import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/ai/prompt_generate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:langchain_core/chat_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_delivery_test.dart' show alice;

void main() {
  final prefs = Prefs();
  final messages = [ChatMessage.humanText('passage')];
  final key = privacyBookKey(5, DateTime(2026));
  ReadingJob job(ReadingGrant grant) =>
      ReadingJob(alice, active: () => true, grants: {grant}, bookKey: key);

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'aiPrivacy': ['bookText', 'readingInfo', 'notes'],
    });
    await prefs.initPrefs();
  });

  test('upgrading never opts into additional uses or new model purposes', () {
    for (final use in AiExtra.values) {
      expect(
        prefs.aiPrivacy.available(use.data, use),
        isFalse,
        reason: use.name,
      );
    }
    expect(
      ReadingGrant.values.where((g) => g.data == null),
      unorderedEquals([
        ReadingGrant.input,
        ReadingGrant.web,
        ReadingGrant.voice,
        ReadingGrant.tools,
        ReadingGrant.localReportNotes,
      ]),
    );
    expect(
      ReadingGrant.values.where((g) => g.data != null && g.extra == null),
      unorderedEquals([ReadingGrant.selection, ReadingGrant.bookInfo]),
    );
    for (final grant in ReadingGrant.values.where((g) => g.extra != null)) {
      expect(grant.data, grant.extra!.data);
      expect(
        () => job(grant).prepare(messages, grant),
        throwsA(isA<AiPrivacyDenied>()),
        reason: grant.name,
      );
    }
    expect(
      () => prefs.aiPrivacy.toolScope('unclassified').toList(),
      throwsStateError,
    );
    for (final grant in [ReadingGrant.web, ReadingGrant.tools]) {
      expect(() => job(grant).prepare(messages, grant), throwsStateError);
    }
    final prompt = generatePromptTranslate(
      'text',
      'en',
      'zh',
      contextText: 'secret',
    );
    expect(prompt.grant.extra, AiExtra.context);
    expect(
      () => job(prompt.grant).prepare(prompt.buildMessages(), prompt.grant),
      throwsA(isA<AiPrivacyDenied>()),
    );
  });

  test(
    'blocking a book after preparation stops the actual HTTP send',
    () async {
      final request = job(ReadingGrant.selection);
      request.prepare(messages, ReadingGrant.selection);
      var sent = 0;
      final client = ModelHttpClient(
        request,
        transport: MockClient((_) async {
          sent++;
          return http.Response('', 200);
        }),
      );
      addTearDown(client.close);
      final change = prefs.saveAiBookRule(
        AiData.bookText,
        AiBookRule(blacklist: {key}),
      );
      expect(request.current, isFalse);
      expect(await change, isTrue);
      for (final source in [null, '', 'unknown', key]) {
        expect(prefs.aiPrivacy.permits(AiData.bookText, source), isFalse);
      }
      expect(
        prefs.aiPrivacy.permits(
          AiData.bookText,
          privacyBookKey(6, DateTime(2026)),
        ),
        isTrue,
      );
      await expectLater(
        client.post(Uri.parse(alice.url), body: 'passage'),
        throwsA(isA<AiPrivacyDenied>()),
      );
      expect(sent, 0);
      expect(job(ReadingGrant.input).current, isTrue);
    },
  );

  test(
    'review new model entry points and network adapters before shipping',
    () {
      // Review tripwire only. Runtime authorization must stay at the data
      // source and transport, even in files already reviewed here.
      const entryPoints = {
        'providers/ai_chat.dart',
        'service/ai/cover_generation.dart',
        'service/ai/index.dart',
        'service/ai/model_gateway.dart',
        'service/ai/prompt_generate.dart',
        'service/ai/prompt_draft.dart',
        'service/ai/reading_analysis.dart',
        'service/ai/settings_finder.dart',
        'service/reading/report_job.dart',
        'service/translate/ai.dart',
        'service/translate/selection_translation.dart',
        'service/tts/tts_role_model.dart',
        'service/voice/assistant.dart',
        'widgets/ai/ai_chat_stream.dart',
        'widgets/ai/ai_stream.dart',
        'widgets/ai/tool_approval.dart',
        'widgets/reading_page/evidence_sheet.dart',
      };
      const networkAdapters = {
        'providers/fonts.dart',
        'service/ai/ai_model_service.dart',
        'service/ai/ai_request_failure.dart',
        'service/ai/cover_generation.dart',
        'service/ai/hosted_search.dart',
        'service/ai/langchain_ai_config.dart',
        'service/ai/langchain_registry.dart',
        'service/ai/model_gateway.dart',
        'service/convert_to_epub/pdf/conversion_client.dart',
        'service/convert_to_epub/pdf/convert_from_pdf.dart',
        'service/iap/app_store_iap_service.dart',
        'service/network/http_proxy_overrides.dart',
        'service/sync/webdav_connection.dart',
        'service/translate/deepl.dart',
        'service/translate/google_api.dart',
        'service/translate/microsoft_api.dart',
        'service/tts/aliyun/aliyun_tts_backend.dart',
        'service/tts/azure_tts_backend.dart',
        'service/tts/cloud_tts.dart',
        'service/tts/openai_tts_backend.dart',
        'service/vault/transport.dart',
        'service/voice/doubao_file.dart',
        'service/voice/speech.dart',
        'service/voice/speech_transport.dart',
        'utils/check_update.dart',
        'widgets/bookshelf/cover_editor.dart',
        'widgets/bookshelf/pdf_conversion.dart',
        'widgets/voice/file_recognition.dart',
      };
      final model = RegExp(
        r'\bReadingGrant\.(?:input|voice)\b|\b(?:aiGenerateStream|ReadingJob|ChatDelivery)\s*\(|\.sendMessageStream\s*\(',
      );
      final network = RegExp(
        r'package:(?:http|dio|web_socket_channel|langchain_(?!core/)\w+)/|\bHttpClient\s*\(|HttpClient\.new\b|WebSocket\.connect\s*\(',
      );
      final unreviewed = <String>[];
      for (final file in Directory(
        'lib',
      ).listSync(recursive: true, followLinks: false).whereType<File>()) {
        final path = file.path.replaceAll('\\', '/').substring('lib/'.length);
        if (!path.endsWith('.dart') ||
            path.endsWith('.g.dart') ||
            path.endsWith('.freezed.dart') ||
            path.contains('/generated/')) {
          continue;
        }
        final code = file.readAsStringSync();
        if (!entryPoints.contains(path) && model.hasMatch(code)) {
          unreviewed.add(path);
        }
        if (!networkAdapters.contains(path) && network.hasMatch(code)) {
          unreviewed.add(path);
        }
      }
      expect(
        unreviewed,
        isEmpty,
        reason: 'Review sources and permissions, add denial tests and then update the inventory. See docs/ai-privacy.md.',
      );
    },
  );
}
