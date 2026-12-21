import 'package:anx_reader/service/ai/privacy.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/ai_history.dart';
import 'package:anx_reader/service/convert_to_epub/pdf/marker_epub.dart';
import 'package:anx_reader/service/reading/reading_session.dart';
import 'package:anx_reader/service/reading/evidence_report.dart';
import 'package:anx_reader/service/reading/report_job.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:langchain_core/chat_models.dart';
import 'ai_permissions.dart';

const provider = AiProvider(
  id: 'demo',
  protocol: AiProtocol.openai,
  title: 'Model A',
  url: 'https://model.example/v1',
  model: 'fixture',
  apiKeys: [
    AiApiKey(id: '0', key: ''),
    AiApiKey(id: 'a', key: 'fake-A'),
    AiApiKey(id: 'b', key: 'fake-B'),
  ],
);

void main() {
  late Directory root;
  late File a, b;
  var scans = false;
  int reads = 0;
  Future<Map> bridge(Map<String, Object> q) async {
    reads++;
    if (q['kind'] == 'order') {
      return {
        'current': 0,
        'sections': [
          for (final i in [0, 1]) {'id': '$i.xhtml', 'index': i},
        ],
      };
    }
    final i = q['index'] ?? (q['cfi'].toString().startsWith('cfi1') ? 1 : 0);
    if (i == 1 && scans) {
      return {'index': 1, 'page': 2, 'reason': 'noTextLayer'};
    }
    if (q['needle'] != null || q['cfi'].toString().endsWith('-focus')) {
      return {
        'index': i,
        'start': 0,
        'end': 3,
        'total': 6,
        'text': i == 0 ? 'sou' : 'sec',
        'cfi': 'cfi$i-focus',
      };
    }
    return {
      'index': i,
      'start': 0,
      'end': 6,
      'total': 6,
      'text': i == 0 ? 'source' : 'second',
      'cfi': 'cfi$i',
    };
  }

  ReadingSession reader(File f) => ReadingSession(f, bridge, () => true);
  ReadingJob job({int calls = 3, bool notes = false, bool whole = true}) =>
      ReadingJob(
        provider,
        grants: {
          if (whole) ReadingGrant.book else ReadingGrant.chapter,
          if (notes) ReadingGrant.localReportNotes,
        },
        active: () => true,
        rpm: 0,
        maxCalls: calls,
      );
  Future<String> model(SourceRange r) async => jsonEncode([
    {'kind': 'claim', 'summary': '主张', 'quote': r.text.substring(0, 3)},
  ]);

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'aiPrivacy': privacyFixture({AiExtra.chapters}),
    });
    await Prefs().initPrefs();
    root = await Directory.systemTemp.createTemp('editions-');
    a = File('${root.path}/a.epub');
    b = File('${root.path}/b.epub');
    for (final f in [a, b]) {
      MarkerEpub('同题', '同一作者').write(
        {
          'output':
              '<h1>source</h1><p>${f == a ? "甲版" : "乙版"}</p><h2>second</h2>',
        },
        f,
        DateTime(2025),
      );
    }
    if (Platform.environment['ANX_READING_FIXTURES'] == '1') {
      await a.copy('.fvm/edition-a.epub');
      await b.copy('.fvm/edition-b.epub');
    }
    scans = false;
    reads = 0;
  });
  tearDown(() async => root.delete(recursive: true));

  test('a chapter split across calls needs continuous verified ranges, cancellation prevents a follow-up', () async {
    final session = ReadingSession(a, (query) async {
      if (query['kind'] == 'order') {
        return {
          'current': 0,
          'sections': [
            {'index': 0, 'id': 'first'},
          ],
        };
      }
      final start = query['start'] as int;
      return {
        'index': 0,
        'start': start,
        'end': start + 3,
        'total': 6,
        'cfi': 'chunk-$start',
        'text': start == 0 ? 'abc' : 'def',
        'reason': start == 0 ? 'truncated' : null,
      };
    }, () => true);
    final limited = await ReportJob(
      session,
      job(whole: false, calls: 1),
      generate: model,
    ).build(whole: false);
    expect(limited.complete, isFalse);
    expect(limited.ledger.last.start, 3);
    final full = await ReportJob(
      session,
      job(whole: false),
      generate: model,
    ).build(whole: false);
    expect(full.complete, isTrue);
    expect(full.ledger.map((r) => r.start), [0, 3]);
    final started = Completer<void>(), response = Completer<String>();
    final token = job(whole: false);
    final task = ReportJob(
      session,
      token,
      generate: (r) async {
        started.complete();
        return response.future;
      },
    );
    final pending = task.build(whole: false);
    await started.future;
    task.cancel();
    response.complete('[]');
    await expectLater(pending, throwsStateError);
    expect(token.calls, 1);
  });

  // Replay actual post-layout WebKit ledgers from reading_source and
  // reader_search. A deterministic responder keeps user data off the network.
  if (Platform.environment['ANX_REPLAY_RANGES'] == '1') {
    test('WebKit ranges export verified Markdown and locators for both EPUBs and a mixed PDF', () async {
      SourceRange? first;
      for (final fixture in ['a', 'b', 'mixed']) {
        final raw = jsonDecode(
          await File('.fvm/ranges-$fixture.json').readAsString(),
        );
        final file = File(
          fixture == 'mixed' ? '.fvm/mixed.pdf' : '.fvm/edition-$fixture.epub',
        );
        final ranges = raw['ranges'] as List;
        final session = ReadingSession(file, (query) async {
          if (query['kind'] == 'order') return raw['order'];
          if (query['kind'] == 'quote') {
            if (query['needle'] != null || query['cfi'] == raw['q']?['cfi']) {
              return raw['q'];
            }
            return ranges.singleWhere((r) => r['cfi'] == query['cfi']);
          }
          return ranges[query['index'] as int];
        }, () => true);
        final report = await ReportJob(
          session,
          job(calls: 6),
          generate: (r) async {
            final quote = fixture != 'mixed' && r.index == 0
                ? raw['q']['text']
                : r.text;
            return jsonEncode([
              {
                'kind': 'evidence',
                'summary': '合成测试文本，使用离线模拟模型核对引文。',
                'quote': quote,
              },
            ]);
          },
        ).build(whole: true);
        expect(report.complete, fixture != 'mixed');
        expect(report.forOrder([0, 1, 2, 3, 4]).complete, isFalse);
        final restored = EvidenceReport.fromJson(jsonDecode(report.locations));
        for (final e in restored.items) {
          expect(await session.matches(e.quote), isTrue);
        }
        if (fixture == 'a') first = restored.items.last.quote;
        if (fixture == 'b') {
          expect(first!.text, restored.items.last.quote.text);
          expect(first.cfi, restored.items.last.quote.cfi);
          expect(await session.matches(first), isFalse);
        }
        if (fixture == 'mixed') {
          expect(restored.ledger[2].reason, 'noTextLayer');
          expect(restored.items.last.quote.page, 4);
        }
        await File('.fvm/evidence-$fixture.md').writeAsString(report.markdown);
        await File('.fvm/evidence-$fixture.json')
            .writeAsString(report.locations);
      }
    });
  }

  test('only one model POST reaches the approved origin per round, even across SDK retries', () async {
    final token = job(calls: 2);
    var sent = 0;
    final client = ModelHttpClient(
      token,
      transport: MockClient((req) async {
        expect(req.followRedirects, isFalse);
        sent++;
        return http.Response('', 503);
      }),
    );
    addTearDown(client.close);
    final url = Uri.parse('https://model.example/v1/chat/completions');
    await expectLater(client.post(url), throwsStateError);
    token.prepare([ChatMessage.humanText('question')], ReadingGrant.book);
    await expectLater(
      client.post(Uri.parse('https://outside.example/v1')),
      throwsStateError,
    );
    expect((await client.post(url)).statusCode, 503);
    await expectLater(client.post(url), throwsStateError);
    token.prepare([ChatMessage.humanText('next')], ReadingGrant.book);
    token.cancel();
    await expectLater(client.post(url), throwsStateError);
    expect(sent, 1);
  });

  test('same title, identical selected words and CFI, different file refused before lookup', () async {
    final first = reader(a), other = reader(b);
    final q = await first.read(cfi: 'cfi0');
    expect(await first.matches(q), isTrue);
    final before = reads;
    expect(await other.matches(q), isFalse);
    expect(reads, before);
    expect(await first.matches(q.excerpt('our')), isTrue);
    await a.writeAsString('replaced');
    expect(await first.matches(q), isFalse);
  });
  test('chapter grant cannot read a book or private notes, ledger distinguishes missing, truncated and unverified', () async {
    await expectLater(
      ReportJob(
        reader(a),
        job(whole: false),
        generate: model,
      ).build(whole: true),
      throwsStateError,
    );
    expect(reads, 0);
    final chapter = await ReportJob(
      reader(a),
      job(whole: false),
      generate: model,
    ).build(whole: false);
    expect(chapter.complete, isTrue);
    expect(chapter.order, [0]);
    scans = true;
    final scan = await ReportJob(
      reader(a),
      job(),
      generate: model,
    ).build(whole: true);
    expect(scan.complete, isFalse);
    expect(scan.markdown, contains('无文字层'));
    expect(scan.markdown, isNot(contains('已读完')));
    scans = false;
    final limited = await ReportJob(
      reader(a),
      job(calls: 1),
      generate: model,
    ).build(whole: true);
    expect(limited.complete, isFalse);
    expect(limited.ledger.last.reason, 'budget');
    final invalid = await ReportJob(
      reader(a),
      job(),
      generate: (_) async =>
          '[{"kind":"claim","summary":"invented","quote":"not here"}]',
    ).build(whole: true);
    expect(invalid.items, isEmpty);
    expect(invalid.complete, isFalse);
    final forged = EvidenceReport.fromJson({
      ...limited.toJson(),
      'complete': true,
    });
    expect(forged.complete, isFalse);
    int noteReads = 0;
    final noNotes = ReportJob(
      reader(a),
      job(),
      generate: model,
      notes: () async {
        noteReads++;
        return [];
      },
    );
    await expectLater(noNotes.build(whole: true), throwsStateError);
    expect(noteReads, 0);
  });
  test('typed evidence and explicit local notes survive JSON, no credentials or guessed citations', () async {
    final report = await ReportJob(
      reader(a),
      job(notes: true),
      generate: model,
      notes: () async => [(cfi: 'cfi1', note: '本地笔记')],
    ).build(whole: true);
    expect(report.complete, isTrue);
    expect(report.items.last.kind, EvidenceKind.note);
    expect(report.locations, isNot(contains('fake-A')));
    final restored = EvidenceReport.fromJson(jsonDecode(report.locations));
    expect(restored.markdown, report.markdown);
    expect(await reader(a).matches(restored.items.first.quote), isTrue);
    expect(await reader(b).matches(restored.items.first.quote), isFalse);
    expect(restored.items.first.quote.focusCfi, 'cfi0-focus');
    final entry = AiChatHistoryEntry(
      id: 'chat',
      serviceId: 'later',
      model: 'new',
      createdAt: 1,
      updatedAt: 1,
      messages: [ChatMessage.humanText('source'), ChatMessage.ai('ok')],
      completed: true,
      origins: [
        TurnOrigin(1, 'demo', 'fixture', 'Model A', 'selection', [
          report.items.first.quote,
        ]),
      ],
    );
    final copy = AiChatHistoryEntry.fromJson(
      jsonDecode(jsonEncode(entry.toJson())),
    );
    expect(copy.origins.single.recipient, 'Model A');
    expect(copy.origins.single.quotes.single.version, report.version);
  });
  test('concurrent waiters recheck the sliding window and cancelled jobs do not start', () async {
    var time = DateTime(2026);
    final sleepers = <Completer<void>>[];
    final window = CallWindow(
      now: () => time,
      sleep: (_) {
        final c = Completer<void>();
        sleepers.add(c);
        return c.future;
      },
    );
    final calls = <DateTime>[];
    Future<void> send() async {
      await window.reserve(1, () => true);
      calls.add(time);
    }

    await send();
    final waiting = [send(), send()];
    for (final i in [2, 3]) {
      time = time.add(const Duration(minutes: 1));
      for (final s in sleepers.toList()) {
        if (!s.isCompleted) s.complete();
      }
      await Future<void>.delayed(Duration.zero);
      expect(calls.length, i);
    }
    await Future.wait(waiting);
    final token = job(calls: 1);
    await token.before([ChatMessage.humanText('A')], ReadingGrant.book);
    await expectLater(token.before([], ReadingGrant.book), throwsStateError);
    token.cancel();
    await expectLater(token.before([], ReadingGrant.book), throwsStateError);
    expect(token.provider.currentApiKey, 'fake-A');
    final rotated = ModelGateway.rotate([provider], token.provider);
    expect(rotated.single.currentApiKey, 'fake-B');
    expect(ModelGateway.rotate(rotated, token.provider), same(rotated));
    expect(
      ModelGateway.resolve(providers: [provider, provider], id: 'demo'),
      isNull,
    );
  });
}
