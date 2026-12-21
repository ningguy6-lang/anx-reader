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
      return chinese
          ? '仅白名单 ${rule.whitelist.length} 本 · 黑名单 ${rule.blacklist.length} 本'
          : 'Allowlist only (${rule.whitelist.length}) · ${rule.blacklist.length} blocked';
    }
    if (rule.blacklist.isEmpty) {
      return chinese ? '允许所有图书，含新书' : 'All books, including new ones';
    }
    return chinese
        ? '允许黑名单以外的图书 · 已排除 ${rule.blacklist.length} 本'
        : 'All except ${rule.blacklist.length} blocked';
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
  AiBookRule? _failed;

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
    final ok = await Prefs().saveAiBookRule(widget.data, rule);
    if (mounted) setState(() => _failed = ok ? null : rule);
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

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final prefs = Prefs();
    final zh = l.chinese;
    final data = widget.data;
    return Scaffold(
      appBar: AppBar(title: Text(l.bookListLabel(data))),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListenableBuilder(
              listenable: prefs,
              builder: (context, _) {
                final privacy = prefs.aiPrivacy;
                final rule = privacy.rule(data);
                final enabled = privacy.allows(data);
                final saving = prefs.savingPrivacy;
                return FutureBuilder<List<_Entry>>(
                  future: _books,
                  builder: (context, snapshot) {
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
                    final allowed = enabled
                        ? books.where((e) => rule.accepts(e.key)).length
                        : 0;
                    return CustomScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      slivers: [
                        SliverToBoxAdapter(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Card.filled(
                                margin: const EdgeInsets.fromLTRB(
                                  16,
                                  8,
                                  16,
                                  12,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        enabled
                                            ? (zh
                                                  ? '当前允许 $allowed / ${books.length} 本图书'
                                                  : '$allowed of ${books.length} books allowed')
                                            : (zh
                                                  ? '总开关已关闭'
                                                  : 'Category switched off'),
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium,
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        !enabled
                                            ? (zh
                                                  ? '可以先设置图书名单，开启「${l.dataLabel(data)}」后生效。'
                                                  : 'Set up book lists now. They take effect when you enable this category.')
                                            : data == AiData.readingInfo
                                            ? (zh
                                                  ? '限制图书范围后，整库整理和标签管理会停用。'
                                                  : 'Whole-library tools are unavailable with book filters.')
                                            : l.ruleSummary(rule),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (_failed != null)
                                ListTile(
                                  title: Text(
                                    zh ? '保存失败，已暂停此类共享。请重试并核对总开关。' : 'Save failed. Access paused. Retry and check the main switch.',
                                  ),
                                  trailing: TextButton(
                                    onPressed: saving
                                        ? null
                                        : () => _save(_failed!),
                                    child: Text(l.commonRetry),
                                  ),
                                ),
                              SwitchListTile.adaptive(
                                key: const ValueKey('privacy-only-listed'),
                                title: Text(zh ? '仅允许白名单' : 'Allowlist only'),
                                value: rule.onlyListed,
                                subtitle: Text(
                                  rule.onlyListed
                                      ? (zh
                                            ? '只允许白名单内的书。名单为空时不共享任何书，新书默认不共享。'
                                            : 'Only listed books are allowed. An empty list shares nothing. New books stay private.')
                                      : (zh
                                            ? '除黑名单外，所有书都可共享，包括新书。白名单暂不限制范围。'
                                            : 'All books except blocked ones are allowed, including new books. The allowlist is inactive.'),
                                ),
                                onChanged: saving
                                    ? null
                                    : (on) =>
                                          _save(rule.change(onlyListed: on)),
                              ),
                              const Divider(),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  12,
                                  16,
                                  8,
                                ),
                                child: TextField(
                                  key: const ValueKey('privacy-search'),
                                  controller: _search,
                                  onChanged: (_) => setState(() {}),
                                  decoration: InputDecoration(
                                    hintText: zh
                                        ? '搜索书名或作者'
                                        : 'Search by title or author',
                                    prefixIcon: const Icon(Icons.search),
                                    border: const OutlineInputBorder(),
                                    isDense: true,
                                    suffixIcon: _search.text.isEmpty
                                        ? null
                                        : IconButton(
                                            icon: const Icon(Icons.close),
                                            onPressed: () =>
                                                setState(_search.clear),
                                          ),
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                                child: Wrap(
                                  spacing: 8,
                                  children: [
                                    for (final choice in AiBookChoice.values)
                                      ChoiceChip(
                                        key: ValueKey(
                                          'privacy-filter-${choice.name}',
                                        ),
                                        showCheckmark: false,
                                        label: Text(
                                          choice == AiBookChoice.standard
                                              ? (zh ? '全部' : 'All')
                                              : '${l.choiceLabel(choice)} ${choice == AiBookChoice.whitelist ? rule.whitelist.length : rule.blacklist.length}',
                                        ),
                                        selected: _filter == choice,
                                        onSelected: (_) =>
                                            setState(() => _filter = choice),
                                      ),
                                    if ((_filter == AiBookChoice.blacklist &&
                                            rule.blacklist.isNotEmpty) ||
                                        (_filter == AiBookChoice.whitelist &&
                                            rule.whitelist.isNotEmpty))
                                      IconButton(
                                        key: const ValueKey(
                                          'privacy-clear-list',
                                        ),
                                        tooltip: zh
                                            ? '清空${l.choiceLabel(_filter)}'
                                            : 'Clear ${l.choiceLabel(_filter)}',
                                        onPressed: saving
                                            ? null
                                            : () => _clearList(rule),
                                        icon: const Icon(Icons.playlist_remove),
                                      ),
                                  ],
                                ),
                              ),
                            ],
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
                              child: Text(
                                zh
                                    ? '读取书架失败，点此重试'
                                    : 'Could not load books. Retry',
                              ),
                            ),
                          )
                        else if (!snapshot.hasData)
                          const SliverToBoxAdapter(
                            child: LinearProgressIndicator(),
                          )
                        else if (visible.isEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.all(28),
                              child: Text(
                                zh ? '没有符合条件的图书' : 'No matching books',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        SliverList.builder(
                          itemCount: visible.length,
                          itemBuilder: (_, index) {
                            final entry = visible[index];
                            final book = entry.book;
                            final choice = rule.choice(entry.key);
                            final allowed = enabled && rule.accepts(entry.key);
                            return PopupMenuButton<AiBookChoice>(
                              key: ValueKey('privacy-book-${book.id}'),
                              enabled: !saving,
                              tooltip: zh ? '设置图书名单' : 'Change book access',
                              initialValue: choice,
                              itemBuilder: (_) => [
                                for (final value in AiBookChoice.values)
                                  CheckedPopupMenuItem(
                                    key: ValueKey(
                                      'privacy-choice-${value.name}',
                                    ),
                                    value: value,
                                    checked: choice == value,
                                    child: Text(l.choiceLabel(value)),
                                  ),
                              ],
                              onSelected: (value) {
                                if (choice != value &&
                                    rule == prefs.aiPrivacy.rule(data)) {
                                  _save(rule.assign(entry.key, value));
                                }
                              },
                              child: ListTile(
                                leading: Icon(
                                  allowed
                                      ? Icons.check_circle_outline
                                      : Icons.lock_outline,
                                  color: allowed
                                      ? Theme.of(context).colorScheme.primary
                                      : null,
                                  semanticLabel: allowed
                                      ? (zh ? '允许' : 'Allowed')
                                      : (zh ? '禁止' : 'Blocked'),
                                ),
                                title: Text(
                                  book.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  [
                                    if (book.isDeleted) zh ? '回收站' : 'Trash',
                                    book.author,
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(l.choiceLabel(choice)),
                                    const Icon(Icons.arrow_drop_down),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                        const SliverToBoxAdapter(child: SizedBox(height: 24)),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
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
