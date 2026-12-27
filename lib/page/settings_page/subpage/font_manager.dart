import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/font_model.dart';
import 'package:anx_reader/page/settings_page/subpage/fonts.dart';
import 'package:anx_reader/providers/font_list.dart';
import 'package:anx_reader/providers/storage_info.dart';
import 'package:anx_reader/service/font.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

extension on FontScope {
  String get label => switch (this) {
    FontScope.reading => '全局阅读',
    FontScope.book => '单本阅读',
    FontScope.app => '应用界面',
  };
}

bool _fixed(Book? book) =>
    book != null &&
    RegExp(r'\.(pdf|cbz|cbr)$', caseSensitive: false).hasMatch(book.filePath);

class FontManagerPage extends ConsumerStatefulWidget {
  const FontManagerPage({super.key, this.book, this.initialScope});
  final Book? book;
  final FontScope? initialScope;

  @override
  ConsumerState<FontManagerPage> createState() => _FontManagerPageState();
}

class _FontManagerPageState extends ConsumerState<FontManagerPage> {
  late Book? _book = widget.book;
  late FontScope _scope =
      widget.initialScope ??
      (widget.book == null ? FontScope.reading : FontScope.book);
  final _search = TextEditingController();
  final _scroll = ScrollController();
  bool _busy = false;
  List<FontModel> _recent = const [];

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  FontModel? get _selected => switch (_scope) {
    FontScope.reading => Prefs().font,
    FontScope.book => _book == null ? null : Prefs().bookFont(_book!.id),
    FontScope.app => Prefs().appFont ?? FontModel.system,
  };

  void _message(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _chooseBook() async {
    // The picker should also see books excluded by the current shelf filters.
    final books = ref.read(bookListProvider.notifier).loadBooks();
    final book = await showDialog<Book>(
      context: context,
      builder: (_) => _FontBookPicker(books: books),
    );
    if (!mounted || book == null) return;
    setState(() => _book = book);
  }

  Future<void> _apply(FontModel? face) async {
    if (_busy) return;
    if (_scope == FontScope.book && _book == null) {
      await _chooseBook();
      if (!mounted || _book == null) return;
    }
    if (_scope == FontScope.book && _fixed(_book)) return;
    setState(() => _busy = true);
    try {
      await Prefs().setFontFor(_scope, face, bookId: _book?.id);
    } catch (_) {
      if (mounted) _message('未能应用字体，请检查字体文件');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    if (_busy) return;
    setState(() => _busy = true);
    FontImportResult? result;
    try {
      result = await FontLibrary.pick();
      if (!mounted || result == null) return;
      _search.clear();
      _recent = result.fonts;
      ref.invalidate(fontListProvider);
      ref.invalidate(storageInfoProvider);
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } catch (_) {
      if (mounted) _message('导入失败，请检查文件及读取权限');
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    final imported = result.fonts;
    final single = imported.length == 1 ? imported.single : null;
    final useNow =
        single != null &&
        (_scope != FontScope.book || (_book != null && !_fixed(_book)));
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          imported.isEmpty
              ? '未能导入字体'
              : result!.added == 0
              ? '字体已在本机'
              : '已导入 ${result.added} 个字体',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (single != null) _FontSample(face: single),
              if (useNow && _scope == FontScope.book)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text('《${_book!.title}》'),
                ),
              if (imported.length > 1) const Text('这些字体已排在列表前面，点选即可应用。'),
              if (result!.failures.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(result.failures.join('\n')),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(useNow ? '暂不应用' : '知道了'),
          ),
          if (useNow)
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(
                _scope == FontScope.book ? '仅用于本书' : '用于${_scope.label}',
              ),
            ),
        ],
      ),
    );
    if (mounted && confirm == true && single != null) await _apply(single);
  }

  Future<void> _delete(FontModel face) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除本机字体？'),
        content: Text(
          '将删除「${face.label}」的导入副本。使用它的书籍将跟随全局，使用它的全局阅读和应用界面将恢复默认。原始文件保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _busy = true);
    try {
      await FontLibrary.fileOf(face).delete();
      await Prefs().forgetFont(face.path);
      if (!mounted) return;
      ref.invalidate(fontListProvider);
      ref.invalidate(storageInfoProvider);
    } catch (_) {
      if (mounted) _message('未能删除字体');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String get _hint => switch (_scope) {
    FontScope.reading
        when _book != null && Prefs().bookFont(_book!.id) != null =>
      '本书已有单独设置。要使用全局字体，请在「单本阅读」中选择「跟随全局」。',
    FontScope.reading => '用于所有可重排的书籍，已有单独设置的书籍除外。',
    FontScope.book when _fixed(_book) => 'PDF 和漫画保留原页面，无法更换正文的字体。',
    FontScope.book => '仅影响选中的书籍。选择「跟随全局」可取消单独设置。',
    FontScope.app => '用于书架、菜单和设置等界面，阅读正文保持不变。',
  };

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fonts = ref.watch(fontListProvider);
    final query = _search.text.trim().toLowerCase();
    final all = fonts.value ?? [FontModel.system];
    final options =
        <FontModel?>[
              if (_scope == FontScope.book) null,
              if (_scope == FontScope.reading) FontModel.automatic,
              if (_scope != FontScope.app) FontModel.book,
              FontModel.system,
              ..._recent.where(all.contains),
              ...all.where((font) => font.isLocal && !_recent.contains(font)),
            ]
            .where(
              (f) =>
                  query.isEmpty ||
                  (f?.label ?? '跟随全局').toLowerCase().contains(query) ||
                  (f?.path.toLowerCase().contains(query) ?? false),
            )
            .toList();
    final selected = _selected;
    final blocked = _scope == FontScope.book && _fixed(_book);
    return Scaffold(
      appBar: AppBar(
        title: const Text('字体管理'),
        actions: [
          TextButton.icon(
            key: const ValueKey('font-import'),
            icon: const Icon(Icons.add_rounded),
            onPressed: _busy ? null : _import,
            label: const Text('导入字体'),
          ),
          if (EnvVar.enableOnlineFonts)
            IconButton(
              tooltip: L10n.of(context).downloadFonts,
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const FontsSettingPage()),
              ),
              icon: const Icon(Icons.cloud_download_outlined),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: CustomScrollView(
              controller: _scroll,
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  sliver: SliverList.list(
                    children: [
                      SegmentedButton<FontScope>(
                        expandedInsets: EdgeInsets.zero,
                        showSelectedIcon: false,
                        style: SegmentedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                        ),
                        segments: [
                          for (final scope in FontScope.values)
                            ButtonSegment(
                              value: scope,
                              label: Text(scope.label),
                            ),
                        ],
                        selected: {_scope},
                        onSelectionChanged: _busy
                            ? null
                            : (selection) {
                                setState(() {
                                  _scope = selection.single;
                                  _search.clear();
                                });
                                if (_scope == FontScope.book && _book == null) {
                                  _chooseBook();
                                }
                              },
                      ),
                      if (_scope == FontScope.book)
                        ListTile(
                          key: const ValueKey('font-book'),
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.menu_book_outlined),
                          title: Text(
                            _book?.title ?? '选择书籍',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(Icons.unfold_more),
                          onTap: _busy ? null : _chooseBook,
                        ),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Text(
                          _hint,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.onSurfaceVariant),
                        ),
                      ),
                      if (!blocked &&
                          (_scope != FontScope.book || _book != null))
                        _FontSample(face: selected ?? Prefs().font),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _search,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          hintText: '搜索字体',
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: query.isEmpty
                              ? null
                              : IconButton(
                                  onPressed: () => setState(_search.clear),
                                  icon: const Icon(Icons.close),
                                ),
                          filled: true,
                          isDense: true,
                          border: const OutlineInputBorder(
                            borderRadius: BorderRadius.all(Radius.circular(24)),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Text(
                          '支持批量导入 TTF、OTF，单个文件不超过 64 MB。仅保存在本机。',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.onSurfaceVariant),
                        ),
                      ),
                      if (_busy || fonts.isLoading)
                        const LinearProgressIndicator(),
                      if (fonts.hasError)
                        TextButton(
                          onPressed: () => ref.invalidate(fontListProvider),
                          child: const Text('读取字体失败，点击重试'),
                        ),
                      if (options.isEmpty && !fonts.isLoading)
                        const Center(child: Text('未找到匹配的字体')),
                    ],
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 36),
                  sliver: SliverList.builder(
                    itemCount: options.length,
                    itemBuilder: (context, index) {
                      final font = options[index];
                      final checked =
                          !blocked &&
                          selected == font &&
                          (_scope != FontScope.book || _book != null);
                      return ListTile(
                        key: ValueKey('font-choice-${font?.path ?? 'inherit'}'),
                        selected: checked,
                        enabled: !_busy && !blocked,
                        selectedTileColor: colors.secondaryContainer.withAlpha(
                          128,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        leading: Icon(
                          checked
                              ? Icons.check_circle
                              : Icons.radio_button_unchecked,
                        ),
                        title: Text(
                          font?.label ?? '跟随全局',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: font == null
                            ? Text(Prefs().font.label)
                            : font.isLocal
                            ? Text(
                                font.path.replaceFirst(
                                  RegExp(r'--[a-f0-9]{64}(?=\.)'),
                                  '',
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              )
                            : null,
                        onTap: () => _apply(font),
                        trailing:
                            font != null &&
                                font.isLocal &&
                                font.path != FontLibrary.bundled
                            ? IconButton(
                                tooltip: '删除字体',
                                onPressed: _busy ? null : () => _delete(font),
                                icon: const Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                ),
                              )
                            : null,
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FontSample extends StatelessWidget {
  const _FontSample({required this.face});
  final FontModel face;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            face.label,
            style: Theme.of(context).textTheme.labelMedium
                ?.copyWith(color: colors.primary),
          ),
          const SizedBox(height: 6),
          FutureBuilder<void>(
            future: FontLibrary.load(face),
            builder: (context, snapshot) {
              if (snapshot.hasError) return const Text('字体预览不可用');
              if (snapshot.connectionState != ConnectionState.done) {
                return const SizedBox(
                  height: 32,
                  child: Center(child: LinearProgressIndicator()),
                );
              }
              if (face == FontModel.automatic) {
                return Text(
                  Prefs().chineseTypography ? '横排中文正文优先使用宋体' : '保留书中的原始字体',
                );
              }
              return Text(
                face == FontModel.book ? '保留书中的原始字体' : '山月照书窗  Aa 123',
                style: TextStyle(
                  fontFamily: face.isLocal ? face.name : 'sans-serif',
                  fontSize: 22,
                  height: 1.4,
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _FontBookPicker extends StatefulWidget {
  const _FontBookPicker({required this.books});
  final Future<List<Book>> books;
  @override
  State<_FontBookPicker> createState() => _FontBookPickerState();
}

class _FontBookPickerState extends State<_FontBookPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('选择书籍'),
    content: SizedBox(
      width: 440,
      height: 400,
      child: Column(
        children: [
          TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: '搜索书名或作者',
            ),
            onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
          ),
          Expanded(
            child: FutureBuilder<List<Book>>(
              future: widget.books,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return const Center(child: Text('无法读取书架'));
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final books = snapshot.requireData
                    .where(
                      (b) =>
                          b.title.toLowerCase().contains(_query) ||
                          b.author.toLowerCase().contains(_query),
                    )
                    .toList();
                if (books.isEmpty) return const Center(child: Text('没有可选的书籍'));
                return ListView.builder(
                  itemCount: books.length,
                  itemBuilder: (_, i) {
                    final book = books[i];
                    return ListTile(
                      title: Text(
                        book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(_fixed(book) ? '固定版式' : book.author),
                      enabled: !_fixed(book),
                      onTap: () => Navigator.pop(context, book),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
    ],
  );
}
