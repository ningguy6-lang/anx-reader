import 'dart:io';

import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/web_answer.dart';
import 'package:anx_reader/widgets/markdown/styled_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:html/parser.dart' as html;
import 'package:url_launcher/url_launcher.dart';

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
  });
  final AiProvider provider;
  final SearchChoice? choice;
  final ValueChanged<SearchChoice?> onChanged;
  final ValueChanged<String>? switchModel;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final api = SearchApi.identify(provider.url, provider.protocol);
    if (api == null) return const SizedBox.shrink();
    final model = api.supports(provider.model.trim())
        ? provider.model.trim()
        : api.suggestion;
    if (model == null) return const SizedBox.shrink();
    final change = model != provider.model.trim();
    if (change && switchModel == null) return const SizedBox.shrink();
    final mode = provider.searchMode(choice);
    final l = L10n.of(context);
    final on = mode != SearchMode.off;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: FilterChip(
        key: const ValueKey('web-search'),
        selected: on,
        showCheckmark: false,
        avatar: Icon(on ? Icons.travel_explore : Icons.public, size: 17),
        label: Text(mode == SearchMode.deep ? l.aiWebDeep : l.aiWebSearch),
        onSelected: !enabled
            ? null
            : (_) async {
                final result = await showDialog<SearchMode>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    scrollable: true,
                    title: Text(l.aiWebSearch),
                    content: SizedBox(
                      width: 370,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${provider.title} · ${provider.model}',
                            style: Theme.of(ctx).textTheme.titleSmall,
                          ),
                          if (change)
                            Text(
                              '${l.aiWebSwitch} → $model',
                              style: TextStyle(
                                color: Theme.of(ctx).colorScheme.primary,
                              ),
                            ),
                          const SizedBox(height: 12),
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
                        TextButton(
                          key: const ValueKey('web-off'),
                          onPressed: () => Navigator.pop(ctx, SearchMode.off),
                          child: Text(l.aiWebOff),
                        ),
                      if (api.canThink(model))
                        FilledButton.tonal(
                          key: const ValueKey('web-deep'),
                          onPressed: () => Navigator.pop(ctx, SearchMode.deep),
                          child: Text(l.aiWebDeep),
                        ),
                      FilledButton(
                        key: const ValueKey('web-standard'),
                        onPressed: () =>
                            Navigator.pop(ctx, SearchMode.standard),
                        child: Text(l.aiWebSearch),
                      ),
                    ],
                  ),
                );
                if (!context.mounted || result == null) return;
                if (change && result != SearchMode.off) switchModel!(model);
                onChanged(
                  result == SearchMode.off
                      ? null
                      : provider.copyWith(model: model).searchChoice(result),
                );
              },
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
