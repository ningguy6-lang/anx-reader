import 'dart:convert';

import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/tags.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:anx_reader/service/ai/tools/models/bookshelf_organize_plan.dart';
import 'package:anx_reader/service/bookshelf/shelf_commands.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class ShelfApproval extends ConsumerStatefulWidget {
  ShelfApproval(this.output, {this.tags = false})
    : super(key: ValueKey(output));
  final String output;
  final bool tags;
  @override
  ConsumerState<ShelfApproval> createState() => _ShelfApprovalState();
}

class _ShelfApprovalState extends ConsumerState<ShelfApproval> {
  bool _busy = true, _replace = false;
  String? _status;
  late final Map _data = jsonDecode(widget.output)['data'];
  late final ShelfCommands _store = ShelfCommands(
    ref.read(shelfFoldersProvider),
  );
  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final status = await _store.status(_data['commandId']);
      if (mounted) {
        setState(() {
          _status = status;
          _busy = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _status = 'invalid');
    }
  }

  Future<void> _review() async {
    if (_busy) return;
    setState(() => _busy = true);
    final undo = _status == 'applied';
    try {
      final String id = _data['commandId'], revision = _data['revision'];
      final plan = Map<String, dynamic>.from(_data['plan']);
      final command = undo
          ? null
          : widget.tags
          ? await _store.tagPlan(
              plan,
              replace: _replace,
              id: id,
              expected: revision,
            )
          : await _store.organize(
              BookshelfOrganizePlan.fromJson(plan),
              id: id,
              expected: revision,
            );
      if (!mounted) return;
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(undo ? '撤销本次整理？' : '确认以下书架变化？'),
          scrollable: true,
          content: Text(command?.description ?? '仅恢复本次整理改动的文件夹和标签。若书架已变更将停止。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(undo ? '确认撤销' : '确认应用'),
            ),
          ],
        ),
      );
      if (yes != true || !mounted) return;
      if (command == null) {
        await _store.undo(id);
      } else {
        await _store.apply(command);
      }
      if (!mounted) return;
      ref.invalidate(bookListProvider);
      ref.invalidate(groupDaoProvider);
      ref.invalidate(tagListProvider);
      ref.invalidate(bookTagEditorProvider);
      await _init();
    } on ShelfConflict catch (e) {
      AnxToast.show(e.message);
    } catch (_) {
      AnxToast.show('整理未完成，未提交更改，请重新生成计划。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_status == 'undone') return const Text('已撤销');
    if (_status == 'invalid') return const Text('旧计划缺少校验信息，请重新生成');
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.tags && _status == null)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _replace,
            title: const Text('替换所列书籍的标签'),
            subtitle: const Text('默认追加。替换会移除未列出的标签。'),
            onChanged: _busy
                ? null
                : (b) => setState(() => _replace = b == true),
          ),
        FilledButton(
          onPressed: _busy ? null : _review,
          child: Text(_status == 'applied' ? '撤销本次整理' : '预览更改'),
        ),
      ],
    );
  }
}
