import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/reading/reading_session.dart';
import 'package:anx_reader/service/reading/evidence_report.dart';
import 'package:anx_reader/service/reading/report_job.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/utils/save_file_to_download.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class ReportExports extends StatelessWidget {
  const ReportExports(this.report, {super.key});
  final EvidenceReport report;
  Future<void> _save(bool markdown) async {
    try {
      final file = await saveFileToDownload(
        bytes: utf8.encode(markdown ? report.markdown : report.locations),
        fileName:
            'evidence-${report.id.substring(0, 12)}.${markdown ? "md" : "json"}',
        mimeType: markdown ? 'text/markdown' : 'application/json',
      );
      if (file != null) AnxToast.show('已导出');
    } catch (_) {
      AnxToast.show('导出失败，请检查文件权限');
    }
  }

  @override
  Widget build(BuildContext context) => Wrap(
    children: [
      TextButton(
        onPressed: () => _save(true),
        child: const Text('导出 Markdown'),
      ),
      TextButton(onPressed: () => _save(false), child: const Text('导出定位 JSON')),
    ],
  );
}

class EvidenceSheet extends ConsumerStatefulWidget {
  const EvidenceSheet(this.reader, this.bookId, this.jump, {super.key, this.bookKey});
  final SourceReader reader;
  final int bookId;
  final String? bookKey;
  final Future<bool> Function(SourceRange quote) jump;
  @override
  ConsumerState<EvidenceSheet> createState() => _EvidenceSheetState();
}

class _EvidenceSheetState extends ConsumerState<EvidenceSheet> {
  ReportJob? _run;
  bool _whole = false, _private = false;
  int _limit = 8;
  String _progress = '正在核对原书版本';
  List<EvidenceReport> _reports = const [];
  EvidenceReport? _selected;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final version = await widget.reader.version();
      final saved = await EvidenceStore.list(await bookDao.database, version);
      final order = await widget.reader.order();
      final actual = order.sections.map((s) => s.index).toList();
      final reports = [for (final report in saved) report.forOrder(actual)];
      if (mounted) {
        setState(() {
          _ready = true;
          _progress = '';
          _reports = reports;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _progress = '无法核对原书，请重新打开。');
    }
  }

  @override
  void dispose() {
    _run?.cancel();
    super.dispose();
  }

  Future<List<({String cfi, String note})>> _notes() async {
    final db = await bookDao.database;
    final rows = await db.query(
      'tb_notes',
      columns: ['cfi', 'reader_note'],
      where: "book_id=? AND coalesce(reader_note,'')<>''",
      whereArgs: [widget.bookId],
    );
    return [
      for (final r in rows)
        (cfi: r['cfi'] as String, note: r['reader_note'] as String),
    ];
  }

  Future<void> _start(ReadingJob job) async {
    if (_run != null) return;
    final run = ReportJob(widget.reader, job, notes: _private ? _notes : null);
    setState(() {
      _progress = '正在取材';
      _run = run;
    });
    bool live() => mounted && _run == run && job.current;
    try {
      final report = await run.build(
        whole: _whole,
        progress: (i, n) {
          if (live()) {
            setState(() => _progress = '正在核对 $i / $n · 已请求 ${job.calls} 次');
          }
        },
      );
      if (!live()) return;
      final db = await bookDao.database;
      await db.transaction((tx) async {
        if (!live()) throw StateError('已停止');
        await EvidenceStore.save(tx, report);
        if (!live()) throw StateError('已停止');
      });
      if (!live()) return;
      VaultSession.device.schedule();
      setState(() {
        _reports = [report, ..._reports];
        _selected = report;
        _progress = '';
      });
    } on AiPrivacyDenied catch (error) {
      if (mounted && _run == run) {
        setState(() => _progress = L10n.of(context).privacyBlocked(error.data));
      }
    } catch (_) {
      if (live()) setState(() => _progress = '报告未生成，请检查原书、服务和预算。');
    } finally {
      if (mounted && _run == run) setState(() => _run = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    final provider = ModelGateway.resolve(
      providers: ref.watch(aiProvidersProvider),
    );
    final busy = _run != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(selected?.label ?? '原文与证据报告'),
        leading: BackButton(
          onPressed: () {
            if (selected != null) {
              setState(() => _selected = null);
            } else {
              Navigator.pop(context);
            }
          },
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            if (selected != null) ...[
              Text('${selected.status} · ${selected.recipient}'),
              ReportExports(selected),
              ExpansionTile(
                title: Text('覆盖记录（${selected.ledger.length}）'),
                children: [
                  for (final r in selected.ledger)
                    ListTile(
                      title: Text(
                        '${r.page == null ? "第 ${r.index + 1} 节" : "PDF 第 ${r.page} 页"} · ${r.description}',
                      ),
                      subtitle: Text('${r.start}–${r.end} / ${r.total ?? "?"}'),
                    ),
                ],
              ),
              for (final e in selected.items)
                Card(
                  child: ListTile(
                    isThreeLine: true,
                    title: Text('${e.kind.label} · ${e.quote.label}'),
                    subtitle: Text('${e.summary}\n\n「${e.quote.text}」'),
                    trailing: const Icon(Icons.my_location),
                    onTap: () async {
                      final ok = await widget.jump(e.quote);
                      if (!context.mounted) return;
                      if (ok) {
                        Navigator.pop(context);
                      } else {
                        AnxToast.show('版本或引文不一致，未跳转');
                      }
                    },
                  ),
                ),
            ] else ...[
              if (!busy) ...[
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('当前章节 / PDF 页')),
                    ButtonSegment(value: true, label: Text('全书')),
                  ],
                  selected: {_whole},
                  onSelectionChanged: (s) => setState(() => _whole = s.single),
                ),
                const SizedBox(height: 16),
                Text(
                  provider?.canSend == true
                      ? '接收方  ${provider!.title} · ${provider.model}\n${Uri.parse(provider.url).origin}'
                      : '请先配置 AI 服务和模型',
                ),
                const SizedBox(height: 10),
                Text(
                  '将分段发送${_whole ? "全书可取文字" : "当前章节或当前 PDF 页"}，每次最多约 6,000 字符，可能消耗大量 token。达到上限或缺少文字层时标记未覆盖。',
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final n in [8, 40, 200])
                      ChoiceChip(
                        label: Text('最多 $n 次'),
                        selected: n == _limit,
                        onSelected: (_) => setState(() => _limit = n),
                      ),
                  ],
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _private,
                  title: const Text('附上可定位的私人注释'),
                  subtitle: const Text('仅在本机附入报告，不发送给模型。报告和引文随已开启的保险库加密同步。'),
                  onChanged: (v) => setState(() => _private = v == true),
                ),
                if (!Prefs().aiPrivacy.permits(AiData.bookText, widget.bookKey, AiExtra.chapters))
                  AiPrivacyNotice(
                    AiData.bookText,
                    onReturn: () => setState(() => _progress = ''),
                  )
                else
                  FilledButton(
                    onPressed: !_ready || provider?.canSend != true
                        ? null
                        : () => _start(
                            ReadingJob(
                              provider!,
                              bookKey: widget.bookKey,
                              grants: {
                                _whole
                                    ? ReadingGrant.book
                                    : ReadingGrant.chapter,
                                if (_private) ReadingGrant.localReportNotes,
                              },
                              active: () => mounted,
                              maxCalls: _limit,
                              maxCharacters: _limit * 16000,
                            ),
                          ),
                    child: const Text('授权发送并生成报告'),
                  ),
              ] else ...[
                const LinearProgressIndicator(),
                TextButton(
                  onPressed: () {
                    _run?.cancel();
                    setState(() {
                      _run = null;
                      _progress = '已停止';
                    });
                  },
                  child: const Text('停止'),
                ),
              ],
              if (_progress.isNotEmpty) Text(_progress),
              const Divider(),
              const Text('此版本的报告'),
              for (final report in _reports)
                ListTile(
                  title: Text('${report.label} · ${report.status}'),
                  subtitle: Text(
                    '${DateTime.fromMillisecondsSinceEpoch(report.created)}\n${report.recipient}',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: busy ? null : () => setState(() => _selected = report),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
