import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:anx_reader/enums/lang_list.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/widgets/ai/web_search.dart';
import 'package:anx_reader/service/translate/index.dart';
import 'package:anx_reader/service/translate/selection_translation.dart';
import 'package:anx_reader/widgets/ai/selection_prompt_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

class TranslationMenu extends ConsumerStatefulWidget {
  const TranslationMenu({
    super.key,
    required this.content,
    required this.decoration,
    required this.axis,
    this.contextText,
    this.onModalChanged,
    this.lookup,
  });
  final String content;
  final BoxDecoration decoration;
  final Axis axis;
  final String? contextText;
  final ValueChanged<bool>? onModalChanged;
  final BookExamples? lookup;

  @override
  ConsumerState<TranslationMenu> createState() => _TranslationMenuState();
}

class _TranslationMenuState extends ConsumerState<TranslationMenu> {
  String? get _bookKey => ReaderScope.of(context)?.privacyKey;
  bool get _allowed => Prefs().aiPrivacy.permits(
    AiData.bookText, _bookKey,
    Prefs().translateService == TranslateService.ai &&
      (_scope == TranslationScope.nearby || _scope == TranslationScope.book)
        ? AiExtra.context : null,
  );
  Timer? _timer;
  SelectionTranslation? _job;
  AiProvider? _provider;
  Widget? _otherService;
  late TranslationScope _scope;
  String _result = '';
  bool _busy = false;
  bool _blocked = false;
  bool _failed = false;
  SearchFailure? _webFailure;
  bool _needsConsent = false;
  bool _needsSearchConsent = false;

  TranslationScope get _defaultScope => Prefs().translateWithContext
      ? TranslationScope.nearby
      : TranslationScope.selection;

  @override
  void initState() {
    super.initState();
    _scope = _defaultScope;
    _queue();
  }

  @override
  void didUpdateWidget(TranslationMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content != widget.content) {
      _scope = _defaultScope;
      _queue();
    } else if (oldWidget.contextText != widget.contextText &&
        _scope == TranslationScope.nearby) {
      _queue();
    }
  }

  void _cancel() {
    _timer?.cancel();
    _job?.close();
    _job = null;
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  void _queue() {
    _cancel();
    _blocked = false;
    _busy = true;
    _result = '';
    _otherService = null;
    _failed = false;
    _webFailure = null;
    _needsConsent = false;
    _needsSearchConsent = false;
    _timer = Timer(const Duration(milliseconds: 220), _start);
  }

  void _refresh() => setState(_queue);

  Future<void> _start({AiProvider? approved}) async {
    if (!_allowed) {
      setState(() {
        _blocked = true;
        _busy = false;
      });
      return;
    }
    if (Prefs().translateService != TranslateService.ai) {
      setState(() {
        _otherService = translateText(widget.content, bookKey: _bookKey);
        _busy = false;
      });
      return;
    }

    final providers = ref.read(aiProvidersProvider.notifier);
    final provider = providers.getSelectedProvider();
    _provider = provider;
    if (provider == null ||
        !SelectionTranslation.configured(provider) ||
        Prefs().shouldShowHint(HintKey.aiDataSharingConsent)) {
      setState(() {
        _busy = false;
        _needsConsent = SelectionTranslation.configured(provider);
      });
      return;
    }
    if (_scope == TranslationScope.web && approved != provider) {
      setState(() {
        _busy = false;
        _needsSearchConsent = SearchApi.forProvider(provider) != null;
        _failed = !_needsSearchConsent;
      });
      return;
    }
    final job = SelectionTranslation(
      provider,
      ref.read(selectionModelProvider),
      bookKey: _bookKey,
    );
    final player = ReaderScope.of(context)?.player;
    final selection = widget.content;
    setState(() {
      _job = job;
      _busy = true;
      _needsSearchConsent = false;
    });
    try {
      await job.translate(
        text: selection,
        from: Prefs().translateFrom,
        to: Prefs().translateTo,
        scope: _scope,
        nearby: widget.contextText,
        lookup:
            widget.lookup ??
            (player == null
                ? null
                : (term) => player.translationExamples(term, selection)),
        onText: (answer) {
          if (mounted && _job == job) setState(() => _result = answer);
        },
      );
      if (!mounted || _job != job) return;
      setState(() => _busy = false);
      if (provider.apiKeys.length > 1) {
        providers.advanceKeyIndex(provider.id, sent: provider);
      }
    } catch (error) {
      if (!mounted || _job != job) return;
      setState(() {
        _webFailure = error is SearchFailure ? error : null;
        _failed = true;
        _busy = false;
      });
    }
  }

  Future<void> _edit({required bool prompt}) async {
    widget.onModalChanged?.call(true);
    ReaderScope.of(context)?.page?.releaseReaderFocusForChrome();
    try {
      if (prompt) {
        final changed = await editSelectionPrompt(context);
        if (mounted && changed) _refresh();
      } else {
        _cancel();
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const AiProviderListPage()),
        );
        if (mounted) _refresh();
      }
    } finally {
      if (mounted) widget.onModalChanged?.call(false);
    }
  }

  Widget _picker<T>({
    required String id,
    required T value,
    required Iterable<T> options,
    required String Function(T) label,
    required ValueChanged<T> select,
    String? Function(T)? hint,
  }) {
    return MenuAnchor(
      style: const MenuStyle(
        maximumSize: WidgetStatePropertyAll(Size(300, 320)),
      ),
      menuChildren: [
        for (final option in options)
          PointerInterceptor(
            child: MenuItemButton(
              key: ValueKey('$id-$option'),
              leadingIcon: option == value
                  ? const Icon(Icons.check, size: 16)
                  : const SizedBox(width: 16),
              onPressed: () {
                if (option == value) return;
                select(option);
                _refresh();
              },
              child: hint == null
                  ? Text(label(option))
                  : SizedBox(
                      width: 192,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label(option)),
                            if (hint(option) case final detail?)
                              Text(
                                detail,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
      ],
      builder: (context, controller, _) => TextButton(
        key: ValueKey(id),
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label(value),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Icon(Icons.arrow_drop_down, size: 16),
          ],
        ),
      ),
    );
  }

  Widget _language(bool from) => _picker<LangListEnum>(
    id: from ? 'translate-from' : 'translate-to',
    value: from ? Prefs().translateFrom : Prefs().translateTo,
    options: LangListEnum.values.where(
      (lang) => from || lang != LangListEnum.auto,
    ),
    label: (lang) => lang.getNative(context),
    select: (lang) {
      if (from) {
        Prefs().translateFrom = lang;
      } else {
        Prefs().translateTo = lang;
      }
    },
  );

  Widget _scopePicker(L10n labels) => _picker<TranslationScope>(
    id: 'translate-scope',
    value: _scope,
    options: TranslationScope.values.where(
      (s) =>
          s != TranslationScope.web || SearchApi.forProvider(_provider) != null,
    ),
    label: (scope) => switch (scope) {
      TranslationScope.selection => labels.selectionOnly,
      TranslationScope.nearby => labels.selectionNearby,
      TranslationScope.book => labels.selectionBook,
      TranslationScope.web => labels.aiWebSearch,
    },
    hint: (scope) => switch (scope) {
      TranslationScope.selection => null,
      TranslationScope.nearby => labels.selectionNearbyHint,
      TranslationScope.book => labels.selectionBookHint,
      TranslationScope.web => labels.aiWebSelect,
    },
    select: (scope) => _scope = scope,
  );

  Widget _answer(L10n labels) {
    final job = _job;
    if (_failed) {
      return Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            _scope == TranslationScope.web
                ? webSearchError(labels, _webFailure ?? const SearchFailure())
                : labels.translateError,
          ),
          TextButton.icon(
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
            label: Text(labels.commonRetry),
          ),
        ],
      );
    }
    if (_needsConsent) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            labels.aiDataSharingContent,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          FilledButton(
            key: const ValueKey('translate-consent'),
            onPressed: () {
              Prefs().setShowHint(HintKey.aiDataSharingConsent, false);
              _refresh();
            },
            child: Text(labels.aiDataSharingAgree),
          ),
        ],
      );
    }
    if (_needsSearchConsent) {
      final provider = _provider!;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${provider.title} · ${provider.model}'),
          Text(
            labels.aiWebSelect,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          FilledButton.icon(
            key: const ValueKey('selection-web-confirm'),
            onPressed: () => _start(approved: provider),
            icon: const Icon(Icons.public, size: 16),
            label: Text(labels.aiWebSearch),
          ),
        ],
      );
    }
    if (!_busy && job == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(labels.aiServiceNotConfigured),
          TextButton.icon(
            key: const ValueKey('translate-configure'),
            onPressed: () => _edit(prompt: false),
            icon: const Icon(Icons.settings_outlined),
            label: Text(labels.settingsAiProviders),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_busy) const LinearProgressIndicator(minHeight: 2),
        const SizedBox(height: 8),
        if (job?.webAnswer != null)
          WebAnswerView(job!.webAnswer!)
        else if (_result.isNotEmpty)
          SelectableText(_result, style: Theme.of(context).textTheme.bodyLarge),
        if (job?.lookingUp == true) Text(labels.selectionLooking),
        if (job != null &&
            !job.lookingUp &&
            (_scope == TranslationScope.book ||
                _scope == TranslationScope.nearby))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              job.reference == null
                  ? labels.selectionFallback
                  : _scope == TranslationScope.book
                  ? '${labels.selectionExamples} · ${job.term} × ${job.examples.length}'
                  : labels.selectionNearby,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  Future<void> _privacy() async {
    _cancel();
    widget.onModalChanged?.call(true);
    try {
      await openAiPrivacy(context);
      if (mounted) {
        setState(() {
          _blocked = true;
          _busy = false;
        });
      }
    } finally {
      if (mounted) widget.onModalChanged?.call(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = L10n.of(context);
    final service = Prefs().translateService;
    final ai = service == TranslateService.ai;
    final theme = Theme.of(context);
    return Container(
      height: widget.axis == Axis.horizontal ? 258 : double.infinity,
      width: widget.axis == Axis.vertical ? 242 : double.infinity,
      decoration: widget.decoration,
      padding: const EdgeInsets.all(8),
      child: Material(
        color: Colors.transparent,
        child: TextButtonTheme(
          data: TextButtonThemeData(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              minimumSize: const Size(24, 36),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          child: IconButtonTheme(
            data: IconButtonThemeData(
              style: IconButton.styleFrom(
                minimumSize: const Size(32, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.all(5),
                iconSize: 18,
              ),
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        flex: 6,
                        child: _picker<TranslateService>(
                          id: 'translate-service',
                          value: service,
                          options: TranslateService.activeValues,
                          label: (item) => item == TranslateService.ai
                              ? labels.selectionAiTranslate
                              : item.getLabel(context),
                          select: (item) {
                            Prefs().translateService = item;
                            _scope = _defaultScope;
                          },
                        ),
                      ),
                      Expanded(flex: 4, child: _language(true)),
                      const Icon(Icons.arrow_forward, size: 15),
                      Expanded(flex: 5, child: _language(false)),
                      if (ai)
                        IconButton(
                          key: const ValueKey('translate-prompt'),
                          tooltip: labels.selectionPrompt,
                          onPressed: () => _edit(prompt: true),
                          icon: const Icon(Icons.tune),
                        ),
                    ],
                  ),
                  if (ai)
                    Row(
                      children: [
                        Expanded(flex: 5, child: _scopePicker(labels)),
                        Expanded(
                          flex: 6,
                          child: TextButton(
                            onPressed: () => _edit(prompt: false),
                            child: Text(
                              _provider == null
                                  ? labels.settingsAiServices
                                  : '${_provider!.title} · ${_provider!.model}',
                              style: theme.textTheme.labelSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: labels.commonRetry,
                          onPressed: _busy || _job == null ? null : _refresh,
                          icon: const Icon(Icons.refresh),
                        ),
                        IconButton(
                          tooltip: labels.commonCopy,
                          onPressed: _result.isEmpty || _failed
                              ? null
                              : () => Clipboard.setData(
                                  ClipboardData(text: _result),
                                ),
                          icon: const Icon(Icons.copy_outlined),
                        ),
                      ],
                    ),
                  const Divider(height: 12),
                  Text(
                    widget.content,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (!_allowed)
                    TextButton.icon(
                      onPressed: _privacy,
                      icon: const Icon(Icons.lock_outline),
                      label: Text(labels.privacyBlocked(AiData.bookText)),
                    )
                  else if (_blocked)
                    TextButton(
                      onPressed: _refresh,
                      child: Text(labels.commonRetry),
                    )
                  else if (ai)
                    _answer(labels)
                  else
                    _otherService ??
                        const LinearProgressIndicator(minHeight: 2),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
