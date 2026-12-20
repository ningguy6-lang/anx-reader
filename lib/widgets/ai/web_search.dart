import 'dart:io';

import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/web_answer.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/ai/request_error.dart';
import 'package:anx_reader/service/ai/ai_request_failure.dart';
import 'package:anx_reader/widgets/markdown/styled_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:html/parser.dart' as html;
import 'package:url_launcher/url_launcher.dart';

String webSearchError(L10n l, SearchFailure error) {
  final failure = error.failure;
  if (failure == null) return l.aiWebFailed;
  if (failure.problem == AiProblem.parameters) {
    final reason = l.chinese
        ? '服务拒绝了联网请求，请检查模型和接口是否支持联网搜索。'
        : 'Search request rejected. Check whether the model and endpoint support web search.';
    return [reason, if (failure.details.isNotEmpty) failure.details].join('\n');
  }
  return '${l.aiWebSearch} · ${aiRequestError(l, failure)}';
}

/// Consent is confined to this conversation, provider, endpoint and model.
typedef SearchChoice = ({
  String id,
  String url,
  AiProtocol protocol,
  String model,
  SearchMode mode,
});

extension ActiveSearch on AiProvider {
  SearchChoice searchChoice(SearchMode mode) =>
      (id: id, url: url, protocol: protocol, model: model, mode: mode);
  SearchMode searchMode(SearchChoice? choice) =>
      choice != null && choice == searchChoice(choice.mode)
      ? choice.mode
      : SearchMode.off;
}

class WebSearchButton extends StatelessWidget {
  const WebSearchButton({
    super.key,
    required this.provider,
    required this.choice,
    required this.onChanged,
    this.enabled = true,
    this.switchModel,
    this.useModelEffort = false,
  });
  final AiProvider provider;
  final SearchChoice? choice;
  final ValueChanged<SearchChoice?> onChanged;
  final ValueChanged<String>? switchModel;
  final bool enabled, useModelEffort;

  @override
  Widget build(BuildContext context) {
    final custom = isCustomAiProfile(provider.id);
    final api = custom
        ? SearchApi.forProvider(provider)
        : SearchApi.identify(provider.url, provider.protocol);
    if (api == null) return const SizedBox.shrink();
    final model = custom || api.supports(provider.model.trim())
        ? provider.model.trim()
        : api.suggestion;
    if (model == null) return const SizedBox.shrink();
    final change = model != provider.model.trim();
    if (change && switchModel == null) return const SizedBox.shrink();
    final mode = provider.searchMode(choice);
    final l = L10n.of(context);
    final on = mode != SearchMode.off;
    final target = change ? provider.chooseModel(model) : provider;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ChatControl(
      key: const ValueKey('web-search'),
      icon: on ? Icons.travel_explore_rounded : Icons.public_rounded,
      label: mode == SearchMode.deep
          ? l.aiWebDeep
          : on && l.chinese
          ? '联网已开启'
          : l.aiWebSearch,
      selected: on,
      onPressed: !enabled
          ? null
          : () async {
              final result = await showDialog<SearchMode>(
                context: context,
                builder: (ctx) => AlertDialog(
                  scrollable: true,
                  insetPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 24,
                  ),
                  title: Row(
                    children: [
                      CircleAvatar(
                        backgroundColor: colors.primaryContainer,
                        foregroundColor: colors.onPrimaryContainer,
                        child: const Icon(Icons.travel_explore_rounded),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Text(l.aiWebSearch)),
                    ],
                  ),
                  content: SizedBox(
                    width: 390,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: colors.surfaceContainerHighest.withValues(
                              alpha: 0.6,
                            ),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${provider.title} · ${Uri.parse(provider.url.trim()).authority}',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                change ? '${l.aiWebSwitch} → $model' : model,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: colors.primary,
                                ),
                              ),
                              if (useModelEffort && target.levels.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(
                                    '${l.thinkingTitle} · ${l.effortName(target.effort)}',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        if (custom)
                          _SearchNote(
                            Icons.dns_outlined,
                            l.chinese
                                ? '使用当前接口和模型'
                                : 'Use the current gateway and model',
                            l.chinese ? '由服务端决定是否支持。失败时显示错误，不自动换模型或重试。' : 'Support depends on the service. Errors are shown without switching models or retrying.',
                          ),
                        if (l.chinese) ...[
                          const _SearchNote(
                            Icons.chat_bubble_outline_rounded,
                            '仅限这次对话',
                            '模型可根据本次输入生成查询，发给搜索服务。切换服务或模型后需要重新开启。',
                          ),
                          const _SearchNote(
                            Icons.shield_outlined,
                            '不调用本地工具',
                            '不会自动读取书库、笔记或过往消息。输入框里的选文会随问题发送。',
                          ),
                          const _SearchNote(
                            Icons.toll_outlined,
                            '用量提示',
                            '搜索和模型思考可能额外计费。',
                          ),
                        ] else
                          Text(l.aiWebConsent),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(l.commonCancel),
                    ),
                    if (on)
                      FilledButton.tonal(
                        key: const ValueKey('web-off'),
                        onPressed: () => Navigator.pop(ctx, SearchMode.off),
                        child: Text(l.aiWebOff),
                      ),
                    if (!useModelEffort && api.canThink(model))
                      FilledButton.tonal(
                        key: const ValueKey('web-deep'),
                        onPressed: () => Navigator.pop(ctx, SearchMode.deep),
                        child: Text(l.aiWebDeep),
                      ),
                    if (!on || !useModelEffort)
                      FilledButton(
                        key: const ValueKey('web-standard'),
                        onPressed: () => Navigator.pop(
                          ctx,
                          useModelEffort
                              ? SearchMode.configured
                              : SearchMode.standard,
                        ),
                        child: Text(
                          l.chinese
                              ? (change ? '切换并开启' : '开启联网')
                              : l.aiWebSearch,
                        ),
                      ),
                  ],
                ),
              );
              if (!context.mounted || result == null) return;
              if (change && result != SearchMode.off) switchModel!(model);
              onChanged(
                result == SearchMode.off ? null : target.searchChoice(result),
              );
            },
    );
  }
}

class _SearchNote extends StatelessWidget {
  const _SearchNote(this.icon, this.title, this.text);
  final IconData icon;
  final String title, text;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: theme.colorScheme.primary, size: 19),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                const SizedBox(height: 3),
                Text(
                  text,
                  style: theme.textTheme.bodySmall?.copyWith(
                    height: 1.45,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class WebAnswerView extends StatelessWidget {
  const WebAnswerView(this.answer, {super.key, this.fontSize});
  final WebAnswer answer;
  final double? fontSize;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final style = Theme.of(context).textTheme.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        StyledMarkdown(
          data: answer.markdown,
          fontSize: fontSize,
          allowImages: false,
        ),
        if (answer.suggestions case final String markup)
          _GoogleSuggestions(markup, key: ValueKey(markup)),
        const SizedBox(height: 6),
        if (answer.sources.isEmpty)
          Text(l.aiWebMissing, style: style)
        else
          WebSources(answer.sources),
      ],
    );
  }
}

/// Keep the provider's search suggestions together with the grounded answer.
/// Never load the destination in the app or give suggestions a reader bridge.
class _GoogleSuggestions extends StatelessWidget {
  const _GoogleSuggestions(this.markup, {super.key});
  final String markup;

  @override
  Widget build(BuildContext context) {
    if (Platform.isLinux) {
      final fragment = html.parseFragment(markup);
      return Wrap(
        children: [
          for (final link in fragment.querySelectorAll('a[href]'))
            if (webLink(link.attributes['href']) case final Uri url)
              ActionChip(
                label: Text(link.text),
                onPressed: () =>
                    launchUrl(url, mode: LaunchMode.externalApplication),
              ),
        ],
      );
    }
    return SizedBox(
      height: 98,
      width: double.infinity,
      child: InAppWebView(
        initialData: InAppWebViewInitialData(
          data: '''
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">
<meta name="viewport" content="width=device-width, initial-scale=1">
$markup''',
        ),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: false,
          useShouldOverrideUrlLoading: true,
          allowFileAccess: false,
          allowFileAccessFromFileURLs: false,
          allowUniversalAccessFromFileURLs: false,
        ),
        shouldOverrideUrlLoading: (_, action) async {
          final href = action.request.url?.toString();
          if (href == 'about:blank' ||
              href?.startsWith('data:text/html') == true) {
            return NavigationActionPolicy.ALLOW;
          }
          final url = webLink(href);
          if (url != null &&
              (action.hasGesture == true ||
                  action.navigationType == NavigationType.LINK_ACTIVATED)) {
            await launchUrl(url, mode: LaunchMode.externalApplication);
          }
          return NavigationActionPolicy.CANCEL;
        },
      ),
    );
  }
}

class WebSources extends StatelessWidget {
  const WebSources(this.sources, {super.key});
  final List<WebSource> sources;
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          L10n.of(context).aiWebSources,
          style: Theme.of(context).textTheme.labelMedium,
        ),
        for (final (i, source) in sources.indexed)
          TextButton(
            style: TextButton.styleFrom(
              alignment: AlignmentDirectional.centerStart,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () =>
                launchUrl(source.url, mode: LaunchMode.externalApplication),
            child: Text(
              '${i + 1}. ${source.title} · ${source.url.host}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }
}
