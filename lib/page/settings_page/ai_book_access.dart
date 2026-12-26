part of 'ai_privacy.dart';

extension AiBookLabels on L10n {
  String extraLabel(AiExtra use) => switch (use) {
    AiExtra.promptRequirements => dataLabel(AiData.promptTemplate),
    AiExtra.context =>
      chinese
          ? '上下文、书内例句、边读边译和前文摘要'
          : 'Context, examples, page translation and recaps',
    AiExtra.chapters =>
      chinese
          ? '章节、目录、书内搜索和阅读报告'
          : 'Chapters, contents, book search and reports',
    AiExtra.narration =>
      chinese ? '在线朗读和 AI 分角色' : 'Online narration and AI speaker detection',
    AiExtra.pdf =>
      chinese ? '上传整份 PDF 转换' : 'Upload entire PDFs for conversion',
    AiExtra.quotes =>
      chinese
          ? '附带划线原文（还需允许图书原文）'
          : 'Include highlights when book text is allowed',
    AiExtra.counts =>
      chinese ? '在阅读分析中附带笔记数量' : 'Include note counts in reading analysis',
    AiExtra.activity =>
      chinese
          ? '进度、阅读时长、历史和统计分析'
          : 'Progress, time, history and reading analysis',
  };

  String bookListLabel(AiData data) =>
      chinese ? '${dataLabel(data)}的图书名单' : '${dataLabel(data)} book lists';

  String choiceLabel(AiBookChoice choice) => switch (choice) {
    AiBookChoice.standard => chinese ? '跟随默认' : 'Default',
    AiBookChoice.whitelist => chinese ? '白名单' : 'Allowlist',
    AiBookChoice.blacklist => chinese ? '黑名单' : 'Blocklist',
  };

  String ruleSummary(AiBookRule rule) {
    if (rule.empty) {
      return chinese ? '白名单为空，当前不共享任何书' : 'Allowlist empty. No books shared.';
    }
    if (rule.onlyListed) {
      final n = rule.whitelist.length;
      return chinese ? '仅限白名单中的 $n 本' : 'Allowlist only ($n)';
    }
    if (rule.blacklist.isEmpty) {
      return chinese ? '全部图书，含新书' : 'All books, including new ones';
    }
    final n = rule.blacklist.length;
    return chinese ? '排除黑名单中的 $n 本' : 'All except $n blocked';
  }
}

class _BookAccessPage extends StatefulWidget {
  const _BookAccessPage({required this.data, this.loadBooks});
  final AiData data;
  final Future<List<Book>> Function()? loadBooks;
  @override
  State<_BookAccessPage> createState() => _BookAccessState();
}

typedef _Entry = ({Book book, String key, String search});

class _BookAccessState extends State<_BookAccessPage> {
  final _search = TextEditingController();
  late Future<List<_Entry>> _books = _load();
  AiBookChoice _filter = AiBookChoice.standard;
  ({AiBookRule previous, AiBookRule pending})? _failed;

  Future<List<_Entry>> _load() async {
    final books = await (widget.loadBooks?.call() ?? bookDao.selectBooks());
    return [
      for (final b in books)
        (
          book: b,
          key: b.privacyKey,
          search: '${b.title} ${b.author}'.toLowerCase(),
        ),
    ];
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _save(AiBookRule rule) async {
    final prefs = Prefs();
    if (prefs.savingPrivacy) return;
    final previous = prefs.aiPrivacy.rule(widget.data);
    if (identical(previous, rule)) return;
    final ok = await prefs.saveAiBookRule(widget.data, rule);
    if (mounted) {
      setState(() => _failed = ok ? null : (previous: previous, pending: rule));
    }
  }

  Future<void> _clearList(AiBookRule rule) async {
    final l = L10n.of(context);
    final zh = l.chinese;
    final white = _filter == AiBookChoice.whitelist;
    final name = l.choiceLabel(_filter);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh ? '清空$name？' : 'Clear $name?'),
        content: Text(
          zh ? '将移除这份名单中的所有图书，包括未显示的条目。移除后，这些书将跟随默认规则。' : 'All entries, including hidden ones, will follow the default rule.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          FilledButton(
            key: const ValueKey('privacy-confirm-clear'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(zh ? '清空' : 'Clear'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true || Prefs().aiPrivacy.rule(widget.data) != rule) {
      return;
    }
    await _save(
      AiBookRule(
        onlyListed: rule.onlyListed,
        whitelist: white ? const {} : rule.whitelist,
        blacklist: white ? rule.blacklist : const {},
        uses: rule.uses,
      ),
    );
  }

  Future<void> _changeScope(AiBookRule rule, bool limited) async {
    final prefs = Prefs();
    final before = prefs.aiPrivacy;
    if (!limited && before.allows(widget.data)) {
      final l = L10n.of(context);
      final zh = l.chinese;
      final confirmed = await showReaderDialog<bool>(
        context: context,
        builder: (dialog) => ReaderDialog(
          title: Text(zh ? '扩大图书范围？' : 'Allow more books?'),
          content: Text(
            zh
                ? '「${l.dataLabel(widget.data)}」将适用于黑名单以外的所有图书，包括新书。原白名单会保留。'
                : '${l.dataLabel(widget.data)} will apply to all books except blocked ones, including new books. Your allowlist is kept.',
          ),
          actions: [
            ReaderDialogAction(
              label: l.commonCancel,
              onPressed: () => Navigator.pop(dialog),
            ),
            ReaderDialogAction(
              key: const ValueKey('privacy-confirm-broader'),
              primary: true,
              label: zh ? '确认扩大' : 'Allow more books',
              onPressed: () => Navigator.pop(dialog, true),
            ),
          ],
        ),
      );
      if (!mounted ||
          confirmed != true ||
          !identical(before, prefs.aiPrivacy)) {
        return;
      }
    }
    if (rule == prefs.aiPrivacy.rule(widget.data)) {
      await _save(rule.change(onlyListed: limited));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final prefs = Prefs();
    final label = l.dataLabel(widget.data);
    return ReaderComponentTheme.ensure(
      context,
      Scaffold(
        appBar: AppBar(
          title: Text(l.chinese ? '$label · 适用图书' : '$label · Books'),
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: FutureBuilder<List<_Entry>>(
                future: _books,
                builder: (context, snapshot) => ListenableBuilder(
                  listenable: prefs,
                  builder: (context, _) => _body(context, snapshot),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, AsyncSnapshot<List<_Entry>> snapshot) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final prefs = Prefs();
    final privacy = prefs.aiPrivacy;
    final rule = privacy.rule(widget.data);
    final books = snapshot.data ?? const <_Entry>[];
    final query = _search.text.trim().toLowerCase();
    final visible = books
        .where(
          (entry) =>
              (_filter == AiBookChoice.standard ||
                  rule.choice(entry.key) == _filter) &&
              entry.search.contains(query),
        )
        .toList();
    final included = books.where((entry) => rule.accepts(entry.key)).length;
    return CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: _header(
            context,
            rule,
            privacy.allows(widget.data),
            snapshot.hasData ? included : null,
          ),
        ),
        if (snapshot.hasError)
          SliverToBoxAdapter(
            child: TextButton(
              key: const ValueKey('privacy-retry-books'),
              onPressed: () {
                final books = _load();
                setState(() {
                  _books = books;
                });
              },
              child: Text(zh ? '读取书架失败，点此重试' : 'Could not load books. Retry'),
            ),
          )
        else if (!snapshot.hasData)
          const SliverToBoxAdapter(child: LinearProgressIndicator())
        else if (visible.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Text(
                zh ? '没有符合条件的图书' : 'No matching books',
                textAlign: TextAlign.center,
              ),
            ),
          )
        else
          SliverList.builder(
            itemCount: visible.length,
            itemBuilder: (context, index) =>
                _bookTile(context, visible[index], rule),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  Widget _header(
    BuildContext context,
    AiBookRule rule,
    bool enabled,
    int? included,
  ) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final saving = Prefs().savingPrivacy;
    final theme = Theme.of(context);
    final s = ui.AnxTheme.of(context);
    final title = zh ? '仅限指定图书' : 'Selected books only';
    final hint = [
      if (rule.onlyListed)
        zh ? '只允许勾选的书，新书默认不选。' : 'New books start unchecked.'
      else
        zh ? '新书默认加入，取消勾选即可排除。' : 'New books are included. Uncheck to block.',
      if (!enabled)
        zh ? '本类已关闭，勾选不会开启共享。' : 'Sharing is off. Only the list changes.',
      if (enabled && widget.data == AiData.readingInfo && rule.filtered)
        zh ? '整库整理和标签管理已停用。' : 'Library-wide tools are off.',
    ].join(zh ? '' : ' ');
    String filterLabel(AiBookChoice value) => switch (value) {
      AiBookChoice.standard => zh ? '全部' : 'All',
      AiBookChoice.whitelist =>
        '${l.choiceLabel(value)} ${rule.whitelist.length}',
      AiBookChoice.blacklist =>
        '${l.choiceLabel(value)} ${rule.blacklist.length}',
    };
    final canClear = switch (_filter) {
      AiBookChoice.standard => false,
      AiBookChoice.blacklist => rule.blacklist.isNotEmpty,
      AiBookChoice.whitelist => rule.whitelist.isNotEmpty,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: theme.textTheme.titleSmall)),
              const SizedBox(width: 12),
              ui.AnxSwitch(
                key: const ValueKey('privacy-only-listed'),
                compact: true,
                label: title,
                value: rule.onlyListed,
                onChanged: saving
                    ? null
                    : (limited) => _changeScope(rule, limited),
              ),
            ],
          ),
          Text(
            hint,
            style: theme.textTheme.bodySmall?.copyWith(color: s.secondary),
          ),
          if (_failed != null && identical(_failed!.previous, rule))
            TextButton(
              onPressed: saving ? null : () => _save(_failed!.pending),
              child: Text(
                zh
                    ? '保存失败，已暂停此类共享。点此重试'
                    : 'Save failed. Sharing paused. Tap to retry.',
              ),
            ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('privacy-search'),
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: zh ? '搜索书名或作者' : 'Search by title or author',
              prefixIcon: const Center(
                widthFactor: 1,
                heightFactor: 1,
                child: ui.AnxLineIcon(ui.AnxGlyph.search, size: 18),
              ),
              border: OutlineInputBorder(borderRadius: s.corners(12)),
              isDense: true,
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: MaterialLocalizations.of(context)
                          .deleteButtonTooltip,
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(_search.clear),
                    ),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  included == null
                      ? ''
                      : zh
                      ? '已选 $included 本'
                      : '$included selected',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: s.secondary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                flex: 2,
                child: PopupMenuButton<AiBookChoice>(
                  key: const ValueKey('privacy-filter-menu'),
                  tooltip: zh ? '筛选图书名单' : 'Filter book lists',
                  initialValue: _filter,
                  onSelected: (choice) => setState(() => _filter = choice),
                  itemBuilder: (_) => [
                    for (final choice in AiBookChoice.values)
                      CheckedPopupMenuItem(
                        key: ValueKey('privacy-filter-${choice.name}'),
                        value: choice,
                        checked: _filter == choice,
                        child: Text(filterLabel(choice)),
                      ),
                  ],
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            filterLabel(_filter),
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: s.accent,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        ui.AnxLineIcon(
                          ui.AnxGlyph.down,
                          size: 16,
                          color: s.accent,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (canClear)
                IconButton(
                  key: const ValueKey('privacy-clear-list'),
                  tooltip: zh
                      ? '清空${l.choiceLabel(_filter)}'
                      : 'Clear ${l.choiceLabel(_filter)}',
                  onPressed: saving ? null : () => _clearList(rule),
                  icon: const Icon(Icons.playlist_remove),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _bookTile(BuildContext context, _Entry entry, AiBookRule rule) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final prefs = Prefs();
    final book = entry.book;
    final choice = rule.choice(entry.key);
    final description = [
      if (choice != AiBookChoice.standard) l.choiceLabel(choice),
      if (book.isDeleted) zh ? '回收站' : 'Trash',
      if (book.author.isNotEmpty) book.author,
    ];
    return Row(
      children: [
        Expanded(
          child: CheckboxListTile(
            key: ValueKey('privacy-include-${book.id}'),
            value: rule.accepts(entry.key),
            onChanged: prefs.savingPrivacy
                ? null
                : (include) {
                    if (identical(rule, prefs.aiPrivacy.rule(widget.data))) {
                      _save(rule.withBookAllowed(entry.key, include == true));
                    }
                  },
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: const EdgeInsetsDirectional.only(start: 6),
            title: Text(
              book.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: description.isEmpty
                ? null
                : Text(
                    description.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
          ),
        ),
        PopupMenuButton<AiBookChoice>(
          key: ValueKey('privacy-book-${book.id}'),
          enabled: !prefs.savingPrivacy,
          tooltip: zh ? '设置图书名单' : 'Change book list',
          icon: const ui.AnxLineIcon(ui.AnxGlyph.more),
          initialValue: choice,
          itemBuilder: (_) => [
            for (final value in AiBookChoice.values)
              CheckedPopupMenuItem(
                key: ValueKey('privacy-choice-${value.name}'),
                value: value,
                checked: choice == value,
                child: Text(l.choiceLabel(value)),
              ),
          ],
          onSelected: (value) {
            if (mounted &&
                choice != value &&
                identical(rule, prefs.aiPrivacy.rule(widget.data))) {
              _save(rule.assign(entry.key, value));
            }
          },
        ),
      ],
    );
  }
}

/// Identical opt-in in the template list and the privacy center. Checking
/// the box only records the local permission, it never starts a request.
class PromptGenerationConsent extends StatelessWidget {
  const PromptGenerationConsent({super.key, this.recipient});
  final String? recipient;
  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final prefs = Prefs();
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) => CheckboxListTile(
        key: const ValueKey('privacy-promptTemplate'),
        controlAffinity: ListTileControlAffinity.leading,
        contentPadding: const EdgeInsetsDirectional.only(start: 8, end: 16),
        title: Text(l.dataLabel(AiData.promptTemplate)),
        subtitle: Text(
          [
            if (recipient != null) recipient!,
            l.dataDescription(AiData.promptTemplate),
          ].join('\n'),
        ),
        value: prefs.aiPrivacy.canGeneratePrompt,
        onChanged: prefs.savingPrivacy
            ? null
            : (value) async {
                if (!await prefs.savePromptGeneration(value == true) &&
                    context.mounted) {
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text(l.commonError)));
                }
              },
      ),
    );
  }
}
