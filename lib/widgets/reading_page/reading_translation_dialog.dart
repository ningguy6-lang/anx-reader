import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/enums/lang_list.dart';
import 'package:anx_reader/enums/translation_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/web_answer.dart';
import 'package:anx_reader/widgets/ai/web_search.dart';
import 'package:anx_reader/service/translate/index.dart';
import 'package:anx_reader/service/translate/reading_translation.dart';
import 'package:anx_reader/service/translate/selection_translation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

typedef ReadingTranslationChoice = ({
  ReadingTranslationOptions options,
  AiProvider? provider,
});

class ReadingTranslationDialog extends ConsumerStatefulWidget {
  const ReadingTranslationDialog({
    super.key,
    required this.initial,
    this.bookKey,
    this.active = false,
    this.paused = false,
    this.sources = const [],
  });

  final ReadingTranslationOptions initial;
  final String? bookKey;
  final bool active;
  final bool paused;
  final List<WebSource> sources;

  @override
  ConsumerState<ReadingTranslationDialog> createState() =>
      _ReadingTranslationDialogState();
}

class _ReadingTranslationDialogState
    extends ConsumerState<ReadingTranslationDialog> {
  late var _service = widget.initial.service;
  late var _from = widget.initial.from;
  late var _to = widget.initial.to;
  late var _display = widget.initial.display;
  late var _quality = widget.active
      ? widget.initial.quality
      : ReadingQuality.standard;
  late bool _previous = widget.active && widget.initial.includePrevious;
  late var _ahead = widget.active ? widget.initial.ahead : 0;

  String _hint(L10n l) => switch (_quality) {
    ReadingQuality.standard => l.readAlongStandardHint,
    ReadingQuality.extended => l.readAlongLongHint,
    ReadingQuality.research => l.readAlongBookHint,
    ReadingQuality.web => l.aiWebBatch,
  };

  ReadingTranslationOptions _options({bool stop = false}) =>
      ReadingTranslationOptions(
        service: _service,
        from: _from,
        to: _to,
        ahead: _ahead,
        includePrevious: _quality == ReadingQuality.research && _previous,
        display: stop ? TranslationModeEnum.off : _display,
        quality: _service == TranslateService.ai
            ? _quality
            : ReadingQuality.standard,
      );

  Future<void> _apply(AiProvider? provider) async {
    final options = _options();
    if (options.ai) {
      if (!TranslationModelSession.configured(provider)) return;
      final costly = options.quality != ReadingQuality.standard;
      final l = L10n.of(context);
      final accepted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          key: const ValueKey('read-along-warning'),
          scrollable: true,
          icon: Icon(
            costly ? Icons.warning_amber_rounded : Icons.token_outlined,
          ),
          title: Text(costly ? l.readAlongWarning : l.readAlongCost),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${provider!.title} · ${provider.model} · ${Uri.parse(provider.url).origin}',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 8),
              Text(
                '${_from.getNative(context)} → ${_to.getNative(context)}  ·  ${l.readAlongPages(_ahead)}',
              ),
              const SizedBox(height: 12),
              Text(_hint(l)),
              const SizedBox(height: 12),
              const Text('跟读范围为与可见区相交的段落，长段按片段处理。'),
              Text(
                '提前翻译：${_ahead == 0 ? "关闭" : "约 $_ahead 屏"} · 前情：${options.extended ? "允许" : "关闭"} · 书内选词检索：${_quality == ReadingQuality.research ? "允许" : "关闭"}',
              ),
              Text(l.readAlongSending),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.commonCancel),
            ),
            FilledButton(
              key: const ValueKey('read-along-confirm'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.readAlongStart),
            ),
          ],
        ),
      );
      if (!mounted || accepted != true) return;
    }
    Navigator.pop<ReadingTranslationChoice>(context, (
      options: options,
      provider: provider,
    ));
  }

  Widget _dropdown<T>(
    String key,
    String label,
    T value,
    Iterable<T> items,
    String Function(T) title,
    ValueChanged<T> select,
  ) {
    return DropdownButtonFormField<T>(
      key: ValueKey(key),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(
        isDense: true,
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      items: [
        for (final item in items)
          DropdownMenuItem<T>(
            value: item,
            child: Text(
              title(item),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (value) {
        if (value != null) setState(() => select(value));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final ai = _service == TranslateService.ai;
    final providers = ai ? ref.watch(aiProvidersProvider.notifier) : null;
    if (ai) ref.watch(aiProvidersProvider);
    final provider = providers?.getSelectedProvider();
    final webAvailable =
        SearchApi.forProvider(provider)?.supportsBatches == true;
    if (_quality == ReadingQuality.web && !webAvailable) {
      _quality = ReadingQuality.standard;
    }
    final allowed = Prefs().aiPrivacy.permits(AiData.bookText, widget.bookKey, AiExtra.context);
    final ready = !ai || TranslationModelSession.configured(provider);
    final theme = Theme.of(context);
    return AlertDialog(
      scrollable: true,
      title: Text(l.readAlong),
      content: SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!allowed)
              AiPrivacyNotice(AiData.bookText, onReturn: () => setState(() {})),
            SegmentedButton<TranslationModeEnum>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: TranslationModeEnum.bilingual,
                  icon: const Icon(Icons.compare),
                  label: Text(l.bilingual),
                ),
                ButtonSegment(
                  value: TranslationModeEnum.translationOnly,
                  label: Text(l.translationOnly),
                ),
              ],
              selected: {_display},
              onSelectionChanged: (modes) =>
                  setState(() => _display = modes.single),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: _dropdown(
                    'read-from',
                    l.settingsTranslateFrom,
                    _from,
                    LangListEnum.values,
                    (lang) => lang.getNative(context),
                    (lang) => _from = lang,
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(Icons.arrow_forward, size: 18),
                ),
                Expanded(
                  child: _dropdown(
                    'read-to',
                    l.settingsTranslateTo,
                    _to,
                    LangListEnum.values.where(
                      (lang) => lang != LangListEnum.auto,
                    ),
                    (lang) => lang.getNative(context),
                    (lang) => _to = lang,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _dropdown(
              'read-service',
              l.settingsTranslateCurrentService,
              _service,
              ReadingTranslationOptions.services,
              (s) => s == TranslateService.ai
                  ? l.selectionAiTranslate
                  : s.getLabel(context),
              (s) => _service = s,
            ),
            if (ai)
              TextButton.icon(
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const AiProviderListPage(),
                    ),
                  );
                  if (mounted) setState(() {});
                },
                icon: const Icon(Icons.hub_outlined, size: 18),
                label: Text(
                  ready
                      ? '${provider!.title} · ${provider.model}'
                      : l.aiServiceNotConfigured,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            const SizedBox(height: 12),
            Text(l.readAlongAhead, style: theme.textTheme.labelLarge),
            Wrap(
              spacing: 6,
              children: [
                for (final count in ReadingTranslationOptions.pageChoices)
                  ChoiceChip(
                    key: ValueKey('read-ahead-$count'),
                    label: Text('$count'),
                    selected: _ahead == count,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _ahead = count),
                  ),
              ],
            ),
            if (ai) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: [
                  for (final choice in ReadingQuality.values.where(
                    (q) => q != ReadingQuality.web || webAvailable,
                  ))
                    ChoiceChip(
                      key: ValueKey('read-quality-${choice.name}'),
                      selected: choice == _quality,
                      showCheckmark: false,
                      label: Text(switch (choice) {
                        ReadingQuality.standard => l.readAlongStandard,
                        ReadingQuality.extended => l.readAlongLong,
                        ReadingQuality.research => l.selectionBook,
                        ReadingQuality.web => l.aiWebSearch,
                      }),
                      onSelected: (_) => setState(() => _quality = choice),
                    ),
                ],
              ),
              Text(_hint(l), style: theme.textTheme.bodySmall),
              if (_quality == ReadingQuality.research)
                CheckboxListTile(
                  key: const ValueKey('read-along-previous'),
                  value: _previous,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('同时附带前情'),
                  subtitle: Text(l.readAlongLongHint),
                  onChanged: (value) =>
                      setState(() => _previous = value == true),
                ),
              if (widget.sources.isNotEmpty)
                ExpansionTile(
                  title: Text('${l.aiWebSources} · ${widget.sources.length}'),
                  children: [WebSources(widget.sources)],
                ),
              if (_quality != ReadingQuality.standard)
                Text(
                  l.readAlongWarning,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        if (widget.active)
          TextButton(
            key: const ValueKey('read-along-stop'),
            onPressed: () => Navigator.pop<ReadingTranslationChoice>(context, (
              options: _options(stop: true),
              provider: null,
            )),
            child: Text(l.readAlongStop),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.commonCancel),
        ),
        FilledButton(
          key: const ValueKey('read-along-start'),
          onPressed: ready && allowed ? () => _apply(provider) : null,
          child: Text(
            widget.paused
                ? l.commonRetry
                : widget.active
                ? l.commonApply
                : l.readAlongStart,
          ),
        ),
      ],
    );
  }
}
