import '../../l10n/generated/L10n.dart';

import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/reading_time.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/models/statistic_data_model.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/reading_analysis.dart';
import 'package:anx_reader/service/reading/reading_statistics.dart';
import 'package:anx_reader/widgets/markdown/styled_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

Future<void> showReadingAnalysis(
  BuildContext context,
  StatisticDataModel chart,
) {
  final period = StatisticsPeriod.fromChart(chart);
  final statistics = readingTimeDao.database.then(
    (db) => ReadingStatistics.load(db, period),
  );
  return showDialog<void>(
    context: context,
    builder: (_) => ReadingAnalysisDialog(statistics: statistics),
  );
}

class ReadingAnalysisDialog extends ConsumerStatefulWidget {
  const ReadingAnalysisDialog({super.key, required this.statistics});
  final Future<ReadingStatistics> statistics;
  @override
  ConsumerState<ReadingAnalysisDialog> createState() => _AnalysisState();
}

class _AnalysisState extends ConsumerState<ReadingAnalysisDialog> {
  static const _identifier = AiPrompts.readingAnalysis;
  final _prompt = TextEditingController(text: Prefs().getAiPrompt(_identifier));
  late Future<ReadingStatistics> _statistics = widget.statistics;
  void _reload(ReadingStatistics data) {
    setState(() {
      _statistics = readingTimeDao.database.then(
        (db) => ReadingStatistics.load(db, data.period),
      );
    });
  }

  bool _includeBooks = false;
  bool _confirming = false;
  bool _leaving = false;
  ReadingAnalysisRun? _run;
  ReadingAnalysisRequest? _result;
  String _answer = '', _notice = '';

  @override
  void dispose() {
    _run?.cancel();
    _prompt.dispose();
    super.dispose();
  }

  void _stop() {
    _run?.cancel();
    setState(() {
      _run = null;
      _notice = _answer.isEmpty ? '已停止分析' : '已停止分析，以下为部分结果。';
    });
  }

  Future<void> _start(ReadingAnalysisRequest request) async {
    if (_confirming || _run != null || _leaving) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _confirming = true;
      _notice = '';
    });
    bool allowed() => request.allowed;
    bool unchanged() =>
        mounted &&
        !_leaving &&
        allowed() &&
        ModelGateway.resolve(providers: ref.read(aiProvidersProvider)) ==
            request.provider;

    try {
      final prefs = Prefs();
      if (prefs.readingAnalysisApprovedScope != request.scope) {
        final remember = await _confirm(context, request);
        if (remember == null || !mounted) return;
        if (remember && unchanged()) {
          await prefs.setReadingAnalysisApprovedScope(request.scope);
        }
      }
      if (!mounted || _leaving) return;
      if (!unchanged()) {
        setState(
          () => _notice = allowed() ? '接收模型已变更，请核对后重新发送。' : '隐私设置已变更，请核对后重新发送。',
        );
        return;
      }
    } catch (_) {
      if (mounted) setState(() => _notice = '未能完成发送确认，请重试。');
      return;
    } finally {
      if (mounted) setState(() => _confirming = false);
    }

    late final ReadingAnalysisRun run;
    run = ReadingAnalysisRun(
      request,
      active: () => mounted && !_leaving && _run == run,
    );
    setState(() {
      _run = run;
      _result = request;
      _answer = '';
    });
    try {
      await for (final text in run.answers()) {
        if (!run.job.current) return;
        setState(() => _answer = text);
      }
      if (run.job.current) {
        ref
            .read(aiProvidersProvider.notifier)
            .advanceKeyIndex(request.provider.id, sent: request.provider);
      }
    } on AiPrivacyDenied catch (error) {
      if (mounted && _run == run) {
        setState(() => _notice = L10n.of(context).privacyBlocked(error.data));
      }
    } catch (_) {
      if (run.job.current) {
        setState(
          () => _notice = _answer.isEmpty
              ? '分析未完成，请检查网络、模型和访问凭据后重试。'
              : '连接中断，以下为部分结果。',
        );
      }
    } finally {
      run.cancel();
      if (mounted && _run == run) setState(() => _run = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final theme = Theme.of(context);
    final provider = ModelGateway.resolve(
      providers: ref.watch(aiProvidersProvider),
    );
    return PopScope<void>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _leaving = true;
          _run?.cancel();
        }
      },
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 620,
          height: 700,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 6, 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.auto_awesome_outlined,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text('AI 阅读分析', style: theme.textTheme.titleLarge),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _run?.cancel();
                        Navigator.of(context).pop();
                      },
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              if (result == null)
                Expanded(
                  child: FutureBuilder<ReadingStatistics>(
                    future: _statistics,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return const Center(child: Text('读取统计失败，请关闭后重试。'));
                      }
                      final data = snapshot.data;
                      if (data == null || snapshot.connectionState != ConnectionState.done) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final privacy = Prefs().aiPrivacy;
                      if (!privacy.available(AiData.readingInfo, AiExtra.activity)) {
                        return Center(child: AiPrivacyNotice(AiData.readingInfo, onReturn: () => _reload(data)));
                      }
                      if (!data.compatible(privacy)) {
                        return Center(child: TextButton(onPressed: () => _reload(data), child: const Text('隐私设置已变更，重新统计')));
                      }
                      if (data.seconds == 0) {
                        return Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              '${data.range}\n这段时间暂无阅读记录，请在统计页选择其他日期。',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        );
                      }
                      return _form(data, provider);
                    },
                  ),
                )
              else
                Expanded(child: _report(result)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _form(ReadingStatistics data, AiProvider? provider) {
    final privacy = Prefs().aiPrivacy;
    final theme = Theme.of(context);
    final prompt = _prompt.text.trim();
    final ready = provider != null && provider.canSend;
    final request = !ready || prompt.isEmpty || prompt.length > 4000
        ? null
        : ReadingAnalysisRequest(
            recipient: provider,
            statistics: data,
            prompt: prompt,
            includeBooks: _includeBooks,
          );
    final skip =
        request != null &&
        Prefs().readingAnalysisApprovedScope == request.scope;
    final duration = data.seconds < 60
        ? '${data.seconds} 秒'
        : data.seconds < 3600
        ? '${data.seconds ~/ 60} 分钟'
        : '${data.seconds ~/ 3600} 小时 ${data.seconds % 3600 ~/ 60} 分';
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${data.period.kind} · ${data.range}',
                          style: theme.textTheme.labelLarge,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          duration,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '阅读 ${data.days} 天  ·  ${data.bookCount} 本书'
                          '${privacy.available(AiData.notes, AiExtra.counts) ? "  ·  ${data.notes} 条笔记和标注" : ""}',
                        ),
                        if (privacy.rule(AiData.readingInfo).filtered || privacy.rule(AiData.notes).filtered)
                          const Text('仅统计隐私设置允许的图书和笔记'),
                      ],
                    ),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.smart_toy_outlined),
                  title: Text(ready ? '接收模型' : '请先配置默认 AI 模型'),
                  subtitle: Text(
                    ready
                        ? ReadingAnalysisRequest.recipientLabel(provider)
                        : '选择 AI 服务，设置模型和访问密钥',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _confirming
                      ? null
                      : () async {
                          await Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const AiProviderListPage(),
                            ),
                          );
                          if (mounted) setState(() => _notice = '');
                        },
                ),
                const Divider(height: 1),
                if (data.listedBooks > 0)
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('附上书名和当前进度'),
                    subtitle: Text(
                      '按本期时长选取前 ${data.listedBooks} 本在架书籍，包含每本的阅读时长。',
                    ),
                    value: _includeBooks,
                    onChanged: _confirming
                        ? null
                        : (value) => setState(() {
                            _includeBooks = value;
                            _notice = '';
                          }),
                  ),
                const SizedBox(height: 14),
                TextField(
                  controller: _prompt,
                  enabled: !_confirming,
                  minLines: 3,
                  maxLines: 6,
                  maxLength: 4000,
                  decoration: const InputDecoration(
                    labelText: '分析提示词',
                    alignLabelWithHint: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() => _notice = ''),
                ),
                Wrap(
                  alignment: WrapAlignment.end,
                  children: [
                    TextButton(
                      onPressed: _confirming
                          ? null
                          : () {
                              setState(() {
                                _prompt.text = _identifier.getPrompt();
                                _notice = '';
                              });
                            },
                      child: const Text('恢复默认'),
                    ),
                    TextButton(
                      onPressed:
                          _confirming || prompt.isEmpty || prompt.length > 4000
                          ? null
                          : () async {
                              setState(() => _confirming = true);
                              final ok =
                                  await (prompt ==
                                          _identifier.getPrompt().trim()
                                      ? Prefs().deleteAiPrompt(_identifier)
                                      : Prefs().saveAiPrompt(
                                          _identifier,
                                          prompt,
                                        ));
                              if (!mounted) return;
                              setState(() {
                                _confirming = false;
                                _notice = ok
                                    ? '已保存提示词'
                                    : L10n.of(context).commonError;
                              });
                            },
                      child: const Text('保存提示词'),
                    ),
                  ],
                ),
                if (request != null) ...[
                  Text(
                    _includeBooks
                        ? '将发送统计汇总、所选书籍明细及提示词。'
                        : '仅发送统计汇总和提示词，不附书名、正文或笔记内容。',
                    style: theme.textTheme.bodySmall,
                  ),
                  if (skip) ...[
                    _Preview(request),
                    TextButton.icon(
                      icon: const Icon(Icons.notifications_active_outlined),
                      onPressed: _confirming
                          ? null
                          : () async {
                              await Prefs().setReadingAnalysisApprovedScope(
                                null,
                              );
                              if (mounted) setState(() => _notice = '已恢复发送提醒');
                            },
                      label: const Text('恢复发送提醒'),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
        _footer([
          if (_notice.isNotEmpty) Text(_notice),
          FilledButton.icon(
            icon: const Icon(Icons.auto_awesome, size: 18),
            label: Text(skip ? '发送并分析' : '开始分析'),
            onPressed: _confirming || request == null
                ? null
                : () => _start(request),
          ),
        ]),
      ],
    );
  }

  Widget _report(ReadingAnalysisRequest request) => Column(
    children: [
      if (_run != null) const LinearProgressIndicator(),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(request.range, style: Theme.of(context).textTheme.titleMedium),
            Text(
              ReadingAnalysisRequest.recipientLabel(request.provider),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 20),
            if (_notice.isNotEmpty) Text(_notice),
            if (_answer.isNotEmpty)
              StyledMarkdown(data: _answer, allowImages: false)
            else if (_run != null)
              const Text('正在分析阅读记录…'),
          ],
        ),
      ),
      _footer([
        if (_run != null)
          OutlinedButton.icon(
            onPressed: _stop,
            icon: const Icon(Icons.stop_circle_outlined),
            label: const Text('停止分析'),
          )
        else ...[
          if (_answer.isNotEmpty)
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: _answer));
                if (mounted) {
                  ScaffoldMessenger.maybeOf(context)
                      ?.showSnackBar(const SnackBar(content: Text('已复制分析结果')));
                }
              },
              icon: const Icon(Icons.copy_outlined),
              label: const Text('复制结果'),
            ),
          FilledButton.tonal(
            onPressed: () => setState(() {
              _result = null;
              _answer = _notice = '';
            }),
            child: const Text('调整分析'),
          ),
        ],
      ]),
    ],
  );

  Widget _footer(List<Widget> items) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Divider(height: 1),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 6,
          children: items,
        ),
      ),
    ],
  );
}

class _Preview extends StatelessWidget {
  const _Preview(this.request);
  final ReadingAnalysisRequest request;
  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: const Text('查看完整发送内容'),
    children: [
      SelectableText(
        '${ReadingAnalysisRequest.instruction}\n\n${request.content}',
      ),
    ],
  );
}

// null means cancel. The checkbox has no effect until the user confirms.
Future<bool?> _confirm(BuildContext context, ReadingAnalysisRequest request) {
  var remember = false;
  return showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        scrollable: true,
        title: const Text('发送阅读数据给 AI？'),
        content: SizedBox(
          width: 460,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                ReadingAnalysisRequest.recipientLabel(request.provider),
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 12),
              Text(request.disclosure),
              const SizedBox(height: 10),
              Text(
                '${request.includeBooks ? "" : "不附书名。"}不会读取正文、笔记内容或聊天历史。所选 AI 服务可能计费。',
              ),
              _Preview(request),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: remember,
                title: const Text('相同模型和数据范围不再提醒'),
                onChanged: (v) => update(() => remember = v ?? false),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, remember),
            child: const Text('发送并分析'),
          ),
        ],
      ),
    ),
  );
}
