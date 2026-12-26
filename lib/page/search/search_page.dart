import 'package:anx_reader_ui/anx_ui.dart' as ui;

import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/search_note_group.dart';
import 'package:anx_reader/page/search/settings_index.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/providers/search.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/settings_finder.dart';
import 'package:anx_reader/service/book.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/widgets/book_notes/book_note_tile.dart';
import 'package:anx_reader/widgets/bookshelf/book_item.dart';
import 'package:anx_reader/widgets/voice/recording.dart';
import 'package:anx_reader/widgets/common/container/filled_container.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum _Scope { all, books, notes, settings }

class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key, this.settingsOnly = false});
  final bool settingsOnly;

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  late _Scope _scope = widget.settingsOnly ? _Scope.settings : _Scope.all;
  late List<SettingLink> _index;
  L10n? _locale;
  bool? _developer;
  Timer? _debounce;
  SettingsFinder? _finder;
  List<SettingLink> _suggestions = const [];
  String? _notice;

  bool get _settings => _scope == _Scope.all || _scope == _Scope.settings;
  bool get _ai => _settings && EnvVar.enableAIFeature;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refreshIndex();
  }

  void _refreshIndex() {
    final locale = L10n.of(context);
    final developer = Prefs().developerOptionsEnabled;
    if (locale == _locale && _developer == developer) return;
    _resetAi();
    _locale = locale;
    _developer = developer;
    _index = settingsIndex(context);
  }

  void _resetAi() {
    _finder?.cancel();
    _finder = null;
    _suggestions = const [];
    _notice = null;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _resetAi();
    _scroll.dispose();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _top() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _queryChanged(String value, {bool immediate = false}) {
    _debounce?.cancel();
    setState(_resetAi);
    _top();
    void submit() {
      if (mounted) {
        ref.read(searchQueryProvider.notifier).setQuery(value.trim());
      }
    }

    if (immediate || value.trim().isEmpty || _scope == _Scope.settings) {
      submit();
    } else {
      _debounce = Timer(const Duration(milliseconds: 250), submit);
    }
  }

  void _changeScope(_Scope scope) {
    if (scope == _scope) return;
    _scope = scope;
    _queryChanged(_controller.text, immediate: true);
  }

  Future<void> _open(SettingLink link) async {
    if (_finder != null) setState(_resetAi);
    await link.open(context);
    if (mounted) setState(_refreshIndex);
  }

  Future<void> _findWithAi(AiProvider? shown) async {
    if (_finder != null) {
      setState(_resetAi);
      return;
    }
    final l = L10n.of(context);
    final query = _controller.text.trim();
    if (query.isEmpty) {
      _changeScope(_Scope.settings);
      _focus.requestFocus();
      return;
    }
    if (query.runes.length > SettingsFinder.maxQuery) {
      setState(() => _notice = l.settingsSearchLimit);
      return;
    }
    final recipient = ref
        .read(aiProvidersProvider.notifier)
        .getSelectedProvider();
    if (recipient == null || !recipient.canSend) {
      _focus.unfocus();
      await Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => const AiProviderListPage()),
      );
      if (mounted) setState(_resetAi);
      return;
    }
    // Never send to a different account from the one previewed next to the button.
    if (shown != recipient) {
      setState(() => _notice = l.settingsSearchFailure);
      return;
    }
    _focus.unfocus();
    _top();
    final links = _index;
    final route = ModalRoute.of(context);
    late final SettingsFinder finder;
    finder = SettingsFinder(
      recipient,
      active: () =>
          mounted &&
          _finder == finder &&
          (route == null || route.isCurrent) &&
          _controller.text.trim() == query &&
          ref.read(aiProvidersProvider.notifier).getSelectedProvider() ==
              recipient,
    );
    setState(() {
      _resetAi();
      _finder = finder;
    });
    try {
      final ids = await finder.find(query, [
        for (final link in links) link.path(l),
      ]);
      if (!mounted || _finder != finder) return;
      setState(() {
        _finder = null;
        _suggestions = [for (final i in ids) links[i]];
        if (_suggestions.isEmpty) _notice = l.settingsSearchNoMatch;
      });
    } catch (_) {
      if (!mounted || _finder != finder) return;
      setState(() {
        _finder = null;
        _notice = l.settingsSearchFailure;
      });
    }
  }

  Widget _aiButton(AiProvider? provider, {bool compact = false}) {
    final active = _finder != null;
    final label = active
        ? L10n.of(context).commonCancel
        : L10n.of(context).findSettingsWithAi;
    final icon = Icon(
      active ? Icons.stop_circle_outlined : Icons.auto_awesome_rounded,
      size: 18,
    );
    final key = const ValueKey('ai-find-settings');
    if (compact) {
      return IconButton.filledTonal(
        key: key,
        tooltip: label,
        icon: icon,
        onPressed: () => _findWithAi(provider),
      );
    }
    return FilledButton.tonalIcon(
      key: key,
      icon: icon,
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 12),
      ),
      onPressed: () => _findWithAi(provider),
    );
  }

  Widget _settingsList(List<SettingLink> links, {bool ai = false}) {
    final l = L10n.of(context);
    final short = !ai && _scope == _Scope.all && links.length > 3;
    final visible = short ? links.take(3) : links;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (ai) ...[
              Icon(Icons.auto_awesome_rounded, size: 18, color: colors.primary),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Text(
                ai ? l.settingsSearchSuggestions : l.navBarSettings,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (short)
              TextButton(
                onPressed: () => _changeScope(_Scope.settings),
                child: Text('${l.more} (${links.length})'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Material(
          color: ai
              ? colors.primaryContainer.withValues(alpha: .4)
              : colors.surfaceContainerLow,
          borderRadius:
              ui.AnxTheme.maybeOf(context)?.corners(18) ??
              BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (final (i, entry) in visible.indexed) ...[
                if (i > 0) const Divider(height: 1, indent: 54, endIndent: 16),
                ListTile(
                  dense: true,
                  leading: ui.AnxLineIcon(
                    entry.area?.icon ?? ui.AnxGlyph.settings,
                    size: 21,
                    color: colors.primary,
                  ),
                  title: Text(entry.title, style: theme.textTheme.bodyLarge),
                  subtitle: entry.isArea
                      ? null
                      : Text(
                          [
                            l.navBarSettings,
                            if (entry.area != null) entry.area!.title(l),
                            if (entry.hint != null) entry.hint!,
                          ].join(' › '),
                        ),
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                  onTap: () => _open(entry),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final query = _controller.text.trim();
    final submitted = ref.watch(searchQueryProvider);
    final library =
        _scope != _Scope.settings && query.isNotEmpty && submitted == query
        ? ref.watch(searchResultProvider)
        : null;
    final matches = _settings && (query.isNotEmpty || _scope == _Scope.settings)
        ? SettingLink.search(
            _index,
            query,
            l,
          ).where((s) => !_suggestions.contains(s)).toList()
        : const <SettingLink>[];
    final provider = _ai && query.isNotEmpty
        ? ModelGateway.resolve(providers: ref.watch(aiProvidersProvider))
        : null;
    if (_ai && query.isNotEmpty) {
      ref.listen(aiProvidersProvider, (_, next) {
        if (ModelGateway.resolve(providers: next) != provider && mounted) {
          setState(_resetAi);
        }
      });
    }
    const labels = _Scope.values;
    final sections = <Widget>[];
    if (_suggestions.isNotEmpty) {
      sections.add(_settingsList(_suggestions, ai: true));
    }
    if (matches.isNotEmpty) sections.add(_settingsList(matches));
    if (query.isNotEmpty && _scope != _Scope.settings) {
      if (library == null || library.isLoading) {
        sections.add(const LinearProgressIndicator());
      } else if (library.hasError) {
        sections.add(
          TextButton.icon(
            onPressed: () => ref.invalidate(searchResultProvider),
            icon: const Icon(Icons.refresh_rounded),
            label: Text('${l.books} / ${l.notes} · ${l.commonRetry}'),
          ),
        );
      } else if (library.value case final result?) {
        if (_scope != _Scope.notes && result.books.isNotEmpty) {
          sections.add(
            _SearchResult(
              title: l.books,
              child: _SearchBookResult(books: result.books),
            ),
          );
        }
        if (_scope != _Scope.books && result.noteGroups.isNotEmpty) {
          sections.add(
            _SearchResult(
              title: l.notes,
              child: _SearchNoteResult(group: result.noteGroups),
            ),
          );
        }
      }
    }

    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _resetAi();
      },
      child: Scaffold(
        appBar: AppBar(
          forceMaterialTransparency: true,
          titleSpacing: 0,
          title: Padding(
            padding: const EdgeInsetsDirectional.only(end: 12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact =
                    constraints.maxWidth < 510 ||
                    MediaQuery.textScalerOf(context).scale(14) > 18;
                return TextField(
                  controller: _controller,
                  focusNode: _focus,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onChanged: _queryChanged,
                  onSubmitted: (value) {
                    _debounce?.cancel();
                    ref
                        .read(searchQueryProvider.notifier)
                        .setQuery(value.trim());
                  },
                  decoration: InputDecoration(
                    hintText: _scope == _Scope.settings
                        ? l.settingsSearchHint
                        : l.searchBooksOrNotes,
                    hintMaxLines: 1,
                    prefixIcon: compact
                        ? null
                        : const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DictationButton(
                          controller: _controller,
                          onChanged: _queryChanged,
                        ),
                        if (_controller.text.isNotEmpty)
                          IconButton(
                            icon: const Icon(Icons.close_rounded, size: 18),
                            tooltip: MaterialLocalizations.of(context)
                                .deleteButtonTooltip,
                            onPressed: () {
                              _controller.clear();
                              _queryChanged('');
                              _focus.requestFocus();
                            },
                          ),
                        if (_ai)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: 5),
                            child: _aiButton(provider, compact: compact),
                          ),
                      ],
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(32),
                    ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Row(
                      spacing: 8,
                      children: [
                        for (final scope in labels)
                          ChoiceChip(
                            key: ValueKey('search-${scope.name}'),
                            showCheckmark: false,
                            label: Text(
                              [
                                l.searchScopeAll,
                                l.books,
                                l.notes,
                                l.navBarSettings,
                              ][scope.index],
                            ),
                            selected: _scope == scope,
                            onSelected: (_) => _changeScope(scope),
                          ),
                      ],
                    ),
                  ),
                  if (_ai &&
                      query.isNotEmpty &&
                      (_scope == _Scope.settings || provider?.canSend == true))
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 2, 18, 6),
                      child: Text(
                        provider != null && provider.canSend
                            ? l.settingsSearchDisclosure(
                                '${provider.title} · ${provider.model} · ${Uri.parse(provider.url.trim()).origin}',
                              )
                            : '${l.findSettingsWithAi} · ${l.settingsSearchConfigure}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  if (_finder != null) const LinearProgressIndicator(),
                  Expanded(
                    child: ListView(
                      controller: _scroll,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                      children: [
                        if (_notice != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(_notice!),
                          ),
                        if (sections.isEmpty &&
                            _notice == null &&
                            _finder == null)
                          Padding(
                            padding: const EdgeInsets.only(top: 64),
                            child: Center(
                              child: Text(
                                query.isEmpty
                                    ? l.startTypingToSearch
                                    : l.nothingHere,
                              ),
                            ),
                          ),
                        for (final section in sections)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 18),
                            child: section,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchResult extends ConsumerWidget {
  const _SearchResult({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.titleLarge!
              .copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        FilledContainer(
          width: double.infinity,
          padding: const EdgeInsets.all(12.0),
          child: child,
        ),
      ],
    );
  }
}

class _SearchBookResult extends ConsumerWidget {
  const _SearchBookResult({required this.books});

  final List<Book> books;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMany = books.length > 6;
    final manyFactor = isMany ? 2 : 1;

    final coverWidth = Prefs().bookCoverWidth / 1.5;
    final tileHeight = coverWidth * 2.1 + 55;
    final booksSectionHeight = tileHeight * manyFactor + 32;

    return SizedBox(
      height: booksSectionHeight,
      child: GridView.builder(
        scrollDirection: Axis.horizontal,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: manyFactor,
          mainAxisSpacing: 16,
          crossAxisSpacing: 16,
          childAspectRatio: 2.1 / 1,
        ),
        itemBuilder: (context, index) {
          final book = books[index];
          return BookItem(book: book);
        },
        itemCount: books.length,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 8),
      ),
    );
  }
}

class _SearchNoteResult extends ConsumerWidget {
  const _SearchNoteResult({required this.group});

  final List<SearchNoteGroup> group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      spacing: 18,
      children: [
        ...group.map(
          (item) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.book.title,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              SizedBox(height: 4),
              FilledContainer(
                radius: 16,
                color: Theme.of(context).scaffoldBackgroundColor,
                child: Column(
                  children: [
                    ...item.notes.map(
                      (note) => Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: BookNoteTile(
                          backgroundColor: Theme.of(context)
                              .scaffoldBackgroundColor,
                          note: note,
                          margin: EdgeInsets.zero,
                          onTap: () {
                            pushToReadingPage(
                              ref,
                              context,
                              item.book,
                              cfi: note.cfi,
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
