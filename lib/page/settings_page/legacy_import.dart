import 'package:anx_reader/service/library_files.dart';

import 'dart:async';
import 'dart:io';

import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/service/backup/legacy_webdav.dart';
import 'package:anx_reader/service/backup/local_backup.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:flutter/material.dart';

const originalImportTitle = '导入原版 Anx Reader 云端数据';

class LegacyImportPage extends StatefulWidget {
  const LegacyImportPage(this.session, {super.key});
  final VaultSession session;
  @override
  State<LegacyImportPage> createState() => _LegacyImportPageState();
}

class _LegacyImportPageState extends State<LegacyImportPage> {
  final address = TextEditingController(),
      user = TextEditingController(),
      password = TextEditingController();
  VaultSession get session => widget.session;
  bool get saved =>
      session.unlocked && session.account?.backend == VaultBackend.webdav;
  late bool reuse = saved;
  LegacyWebDav? source;
  OriginalLibrary? preview;
  String database = '', status = '', error = '';
  double? progress;
  bool busy = false, committing = false, cancelled = false;
  OriginalResult? result;

  @override
  void dispose() {
    source?.close();
    address.dispose();
    user.dispose();
    password.dispose();
    super.dispose();
  }

  void _reset() {
    source?.close();
    source = null;
    preview = null;
    progress = null;
    error = '';
  }

  Future<void> _run(String initialStatus, Future<void> Function() task) async {
    if (busy) return;
    setState(() {
      busy = true;
      status = initialStatus;
      cancelled = false;
      error = '';
    });
    try {
      await session.withBackup(task);
    } catch (e) {
      if (!cancelled) {
        error = switch (e) {
          VaultFailure() => e.reason,
          HandshakeException() => 'HTTPS 证书校验失败，请检查地址和证书。',
          SocketException() ||
          TimeoutException() ||
          HttpException() => '网络连接中断，请检查网络后重试。',
          FileSystemException() => '无法写入临时文件，请检查本机剩余空间。',
          _ => '导入未完成，请核对原版书库及文件格式。',
        };
      }
    } finally {
      if (preview == null || cancelled) {
        source?.close();
        source = null;
        preview = null;
      }
      if (mounted) {
        setState(() {
          busy = false;
          committing = false;
          status = '';
          progress = null;
        });
      }
    }
  }

  Future<bool?> _confirmHttp(String origin) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('本次导入使用 HTTP？'),
      content: Text(
        '$origin\n\n'
        'HTTP 不加密网络连接。已加密的文件仍是密文。\n\n'
        'WebDAV 用户名、应用专用密码和原版书库中未加密的内容可能被他人截获。'
        '公网建议使用 HTTPS。',
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('本次使用 HTTP'),
        ),
      ],
    ),
  );

  Future<void> _read() => _run('', () async {
    if (!mounted || cancelled) return;
    final remote = reuse && saved
        ? await session.openOriginalSource()
        : await LegacyWebDav.openTemporary(
            address.text,
            user.text.trim(),
            password.text,
            confirmHttp: _confirmHttp,
          );
    if (remote == null) return;
    if (!mounted || cancelled) {
      remote.close();
      return;
    }
    source = remote;
    setState(() => status = '正在查找原版书库…');
    final versions = await remote.databases();
    if (!mounted || cancelled) return;
    final name = versions.length == 1
        ? versions.single
        : await showDialog<String>(
            context: context,
            builder: (context) => SimpleDialog(
              title: const Text('选择原版数据库'),
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                  child: Text('数字代表数据库格式版本，不代表备份时间。可先查看书架再决定。'),
                ),
                for (final item in versions)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(context, item),
                    child: Text(item),
                  ),
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
              ],
            ),
          );
    if (name == null || !mounted || cancelled) return;
    database = name;
    setState(() => status = '正在读取书架和笔记…');
    final backup = LocalBackup(
      await DBHelper().database,
      await getAnxDocumentDir(),
    );
    if (!mounted || cancelled) return;
    preview = await OriginalLibrary.read(backup, remote, name);
    if (mounted) password.clear();
  });

  Future<void> _merge(Set<int> ids, bool notes, bool reading) =>
      _run('准备下载所选原书…', () async {
        if (cancelled || !mounted) return;
        result = await preview!.merge(
          ids,
          includeNotes: notes,
          includeProgress: reading,
          progress: (done, total) {
            if (mounted && !cancelled) {
              setState(() {
                progress = done / total;
                status = '正在下载原书和封面（${done + 1}/$total）';
              });
            }
          },
          applying: () {
            if (mounted) {
              setState(() {
                committing = true;
                progress = null;
                status = '正在合并到本机书库…';
              });
            }
          },
        );
        _reset();
        LibraryFiles.instance.invalidate();
        session.onSynced?.call();
        session.schedule();
      });

  Widget _field(
    TextEditingController controller,
    String label, {
    bool secret = false,
  }) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: TextField(
      controller: controller,
      obscureText: secret,
      keyboardType: controller == address
          ? TextInputType.url
          : TextInputType.text,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
    ),
  );

  Widget _connection() => ListView(
    padding: const EdgeInsets.all(18),
    children: [
      Text('连接原版 WebDAV', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 8),
      const Text('只读取原版 anx 目录，先查看书架，再选择要下载的书。原网盘的文件保持不变。'),
      if (saved)
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('使用当前 WebDAV 连接'),
          subtitle: Text(session.account!.address),
          value: reuse,
          onChanged: (v) => setState(() {
            reuse = v;
            password.clear();
            error = '';
          }),
        ),
      if (!reuse || !saved) ...[
        _field(address, '原版 WebDAV 地址'),
        ValueListenableBuilder(
          valueListenable: address,
          builder: (context, value, _) {
            if (Uri.tryParse(value.text.trim())?.isScheme('http') != true) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'HTTP 连接不加密，文件本身的加密状态不变。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            );
          },
        ),
        _field(user, '用户名'),
        _field(password, 'WebDAV 应用专用密码', secret: true),
        const SizedBox(height: 8),
        const Text('可填写挂载地址或以 /anx/ 结尾的目录。临时凭据只在本次导入时使用，不会更换当前同步账号。'),
      ],
      const SizedBox(height: 18),
      FilledButton.icon(
        icon: const Icon(Icons.cloud_download_outlined),
        onPressed: busy ? null : _read,
        label: const Text('读取原版书架'),
      ),
      if (error.isNotEmpty) _warning(error),
    ],
  );

  Widget _warning(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Text(
      text,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );

  Widget _summary(OriginalResult done) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      Icon(
        Icons.check_circle_outline_rounded,
        size: 48,
        color: Theme.of(context).colorScheme.primary,
      ),
      const SizedBox(height: 12),
      Text(
        '已合并到本机',
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 16),
      Text(
        '新增 ${done.addedBooks} 本书、${done.addedNotes} 条笔记。已有或重复的书 ${done.existing} 本。',
      ),
      if (done.missing + done.mismatched > 0)
        _warning('已跳过 ${done.missing} 本缺少原书、${done.mismatched} 本校验不符的书及其关联笔记。'),
      if (done.missingCovers > 0) Text('${done.missingCovers} 本书的封面不可用，原书已保留。'),
      if (done.reused > 0) Text('${done.reused} 本已核对本机原书，未重复下载。'),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('完成'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final data = preview;
    return PopScope(
      canPop: !committing,
      child: Scaffold(
        appBar: AppBar(title: const Text(originalImportTitle)),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Offstage(
                    offstage: status.isNotEmpty,
                    child: result != null
                        ? _summary(result!)
                        : data == null
                        ? _connection()
                        : OriginalSelection(
                            database: database,
                            books: data.books,
                            skipped: data.skipped,
                            skippedNotes: data.skippedNotes,
                            error: error,
                            onChange: () => setState(_reset),
                            onImport: _merge,
                          ),
                  ),
                  if (status.isNotEmpty)
                    ListView(
                      padding: const EdgeInsets.all(24),
                      children: [
                        Text(status),
                        const SizedBox(height: 16),
                        LinearProgressIndicator(value: progress),
                        if (!committing)
                          TextButton(
                            onPressed: cancelled
                                ? null
                                : () {
                                    setState(() {
                                      cancelled = true;
                                      status = '正在取消…';
                                    });
                                    source?.close();
                                  },
                            child: const Text('取消'),
                          ),
                      ],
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

class OriginalSelection extends StatefulWidget {
  const OriginalSelection({
    required this.database,
    required this.books,
    required this.skipped,
    required this.skippedNotes,
    required this.error,
    required this.onChange,
    required this.onImport,
    super.key,
  });
  final String database, error;
  final List<OriginalBook> books;
  final int skipped, skippedNotes;
  final VoidCallback onChange;
  final void Function(Set<int>, bool, bool) onImport;
  @override
  State<OriginalSelection> createState() => _OriginalSelectionState();
}

class _OriginalSelectionState extends State<OriginalSelection> {
  final selected = <int>{};
  bool notes = true, reading = true;
  String query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = widget.books
        .where(
          (book) =>
              book.title.toLowerCase().contains(query) ||
              book.author.toLowerCase().contains(query),
        )
        .toList();
    final all =
        filtered.isNotEmpty &&
        filtered.every((book) => selected.contains(book.id));
    final theme = Theme.of(context);
    return Column(
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${widget.database} · ${widget.books.length} 本',
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                          TextButton(
                            onPressed: widget.onChange,
                            child: const Text('更换来源'),
                          ),
                        ],
                      ),
                      const Text(
                        '下载所选原书和封面，按文件内容合并。保留本机已有书名、进度和同位置笔记。不会导入引擎设置或账号。已开启的加密同步会按原计划同步新增内容。',
                      ),
                      if (widget.skipped + widget.skippedNotes > 0)
                        Text(
                          '已排除 ${widget.skipped} 本不兼容的书、${widget.skippedNotes} 条不支持的笔记。',
                        ),
                      Wrap(
                        spacing: 10,
                        children: [
                          FilterChip(
                            label: const Text('笔记和书签'),
                            selected: notes,
                            onSelected: (v) => setState(() => notes = v),
                          ),
                          FilterChip(
                            label: const Text('阅读进度和时长'),
                            selected: reading,
                            onSelected: (v) => setState(() => reading = v),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        decoration: const InputDecoration(
                          hintText: '搜索书名或作者',
                          prefixIcon: Icon(Icons.search),
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        onChanged: (v) =>
                            setState(() => query = v.trim().toLowerCase()),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '已选 ${selected.length} 本，共 ${widget.books.length} 本',
                            ),
                          ),
                          TextButton(
                            onPressed: filtered.isEmpty
                                ? null
                                : () => setState(() {
                                    final ids = filtered.map((book) => book.id);
                                    if (all) {
                                      selected.removeAll(ids);
                                    } else {
                                      selected.addAll(ids);
                                    }
                                  }),
                            child: Text(
                              all
                                  ? '取消全选'
                                  : query.isEmpty
                                  ? '全选'
                                  : '全选搜索结果',
                            ),
                          ),
                        ],
                      ),
                      if (filtered.isEmpty) const Text('没有匹配的书'),
                    ],
                  ),
                ),
              ),
              SliverList.builder(
                itemCount: filtered.length,
                itemBuilder: (_, index) {
                  final book = filtered[index];
                  return CheckboxListTile(
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      [
                        if (book.author.isNotEmpty) book.author,
                        book.format,
                        '${book.notes} 条笔记',
                      ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    value: selected.contains(book.id),
                    onChanged: (value) => setState(() {
                      if (value == true) {
                        selected.add(book.id);
                      } else {
                        selected.remove(book.id);
                      }
                    }),
                  );
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.error.isNotEmpty)
                Text(
                  widget.error,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              FilledButton.icon(
                icon: const Icon(Icons.library_add_outlined),
                onPressed: selected.isEmpty
                    ? null
                    : () => widget.onImport(Set.of(selected), notes, reading),
                label: Text('合并所选书籍（${selected.length}）'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
