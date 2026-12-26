import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/page/settings_page/ai/surface.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:anx_reader/widgets/common/reader_dialog.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:flutter/material.dart';

part 'ai_book_access.dart';
part 'ai_privacy_controls.dart';

extension AiPrivacyLabels on L10n {
  String get privacyTitle => chinese ? 'AI 隐私' : 'AI privacy';

  String dataLabel(AiData data) => switch (data) {
    AiData.bookText => chinese ? '图书原文' : 'Book text',
    AiData.notes => chinese ? '笔记与标注' : 'Notes and highlights',
    AiData.readingInfo => chinese ? '阅读信息' : 'Reading information',
    AiData.promptTemplate =>
      chinese ? '允许 AI 生成提示词' : 'Allow AI prompt generation',
  };

  String dataDescription(AiData data) => switch (data) {
    AiData.promptTemplate =>
      chinese ? '只向对话模型发送你填写的要求和任务说明，不附加原提示词、书库内容或聊天记录。' : 'Only your requirements and task instructions go to the chat model. Existing prompts, library data and chats are excluded.',
    AiData.bookText =>
      chinese ? '允许选文提问和选文翻译' : 'Ask about or translate selected text',
    AiData.notes => chinese ? '允许查找个人笔记' : 'Search personal notes',
    AiData.readingInfo =>
      chinese ? '允许使用书名、作者、书架分组和标签' : 'Share titles, authors, groups and tags',
  };

  String _target(AiToolBlock block) {
    if (block.list != null) return bookListLabel(block.data);
    return block.extra == null
        ? dataLabel(block.data)
        : extraLabel(block.extra!);
  }

  String toolBlockMessage(Iterable<AiToolBlock> missing) {
    final switches = <String>[];
    final lists = <String>[];
    for (final block in missing) {
      final name = dataLabel(block.data);
      switch (block.list) {
        case null:
          final label = block.extra == null
              ? (chinese ? '$name总开关' : '$name switch')
              : extraLabel(block.extra!);
          switches.add(chinese ? '「$label」' : label);
        case AiListBlock.empty:
          lists.add(
            chinese ? '「$name」仅允许白名单，名单为空' : 'The $name allowlist is empty',
          );
        case AiListBlock.wholeLibrary:
          lists.add(
            chinese
                ? '需要整库的「$name」，当前图书名单限制了范围'
                : 'Requires $name for the entire library. Book filters are active',
          );
        case AiListBlock.noSharedBook:
          lists.add(
            chinese ? '图书原文和阅读信息的名单没有共同允许的书' : 'No books are allowed by both book text and reading information lists',
          );
      }
    }
    return [
      if (switches.isNotEmpty)
        chinese
            ? '需开启${switches.join("、")}'
            : 'Enable ${switches.join(" and ")}',
      ...lists,
    ].join(chinese ? '。' : '. ');
  }

  String privacyBlocked(AiData data) {
    if (data == AiData.promptTemplate) {
      return chinese
          ? '提示词生成权限已关闭，原文已保留。'
          : 'Prompt generation is off. Your original text is unchanged.';
    }
    return chinese
        ? '「${dataLabel(data)}」未获授权，请在「$privacyTitle」中检查开关、用途和图书名单。'
        : 'Check the "${dataLabel(data)}" switch, uses and book lists in $privacyTitle.';
  }

  String privacyShortcut(AiPrivacyPreset preset) => switch (preset) {
    AiPrivacyPreset.off => chinese ? '全部关闭' : 'Turn all off',
    AiPrivacyPreset.selection => chinese ? '仅选文' : 'Selection only',
    AiPrivacyPreset.all => chinese ? '全部开启' : 'Turn all on',
  };

  String privacySummary(AiPrivacy privacy) {
    final active = AiData.library.where(privacy.allows);
    if (active.isEmpty) {
      if (privacy.canGeneratePrompt) {
        return chinese ? '仅允许 AI 生成提示词' : 'Only prompt generation is on';
      }
      return chinese ? '未允许共享书库数据' : 'Library sharing is off';
    }
    final summary = switch (privacy.preset) {
      AiPrivacyPreset.selection =>
        chinese ? '选文提问和翻译' : 'Ask about or translate selected text',
      AiPrivacyPreset.all => chinese ? '所有用途已开启' : 'All uses enabled',
      _ => chinese ? '已自定义权限' : 'Custom permissions',
    };
    if (active.every((data) => privacy.rule(data).empty)) {
      return chinese ? '白名单为空，当前不共享图书' : 'Empty allowlists. No books shared';
    }
    if (active.any((data) => privacy.rule(data).filtered)) {
      return chinese ? '$summary · 已限制图书' : '$summary · Book filters on';
    }
    return summary;
  }
}

Future<void> openAiPrivacy(
  BuildContext context, {
  List<String> tools = const [],
  AiData? focus,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (context) {
      final l = L10n.of(context);
      final page = AiPrivacySettings(tools: tools);
      return Scaffold(
        appBar: AppBar(title: Text(l.privacyTitle)),
        body: SafeArea(
          child: focus == null
              ? page
              : SettingFocus(label: l.dataLabel(focus), child: page),
        ),
      );
    },
  ),
);

/// Open the same settings page from a blocked feature. Returning from it
/// does not submit the draft or start a request.
class AiPrivacyNotice extends StatelessWidget {
  const AiPrivacyNotice(this.data, {super.key, this.onReturn});
  final AiData data;
  final VoidCallback? onReturn;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.lock_outline, size: 18),
    label: Text(L10n.of(context).privacyBlocked(data)),
    onPressed: () async {
      await openAiPrivacy(context, focus: data);
      if (context.mounted) onReturn?.call();
    },
  );
}

class AiPrivacySettings extends StatefulWidget {
  const AiPrivacySettings({super.key, this.loadBooks, this.tools = const []});
  final List<String> tools;
  final Future<List<Book>> Function()? loadBooks;

  @override
  State<AiPrivacySettings> createState() => _AiPrivacySettingsState();
}

class _AiPrivacySettingsState extends State<AiPrivacySettings> {
  // Changing a rule briefly revokes the category during persistence.
  // Move the highlight only after the save completes.
  late AiPrivacy _display = Prefs().aiPrivacy;

  Future<void> _save(Future<bool> operation) async {
    if (!await operation && mounted) {
      final l = L10n.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            l.chinese ? '保存失败，请重试。新授权未生效，已关闭的权限仅本次生效。' : 'Save failed. Retry to keep changes. Newly granted access stays off. Revocations apply only until restart.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = Prefs();
    return ReaderComponentTheme.ensure(
      context,
      ListenableBuilder(
        listenable: prefs,
        builder: (context, _) {
          if (!prefs.savingPrivacy) _display = prefs.aiPrivacy;
          final page = _PrivacyPanel(
            privacy: _display,
            loadBooks: widget.loadBooks,
            save: _save,
          );
          if (widget.tools.isEmpty) return page;
          final missing = widget.tools.expand(_display.toolBlocks).toSet();
          return Column(
            children: [
              _ToolPrivacyStatus(tools: widget.tools, missing: missing),
              Expanded(
                child: SettingFocus(
                  label: missing.isEmpty
                      ? ''
                      : L10n.of(context)._target(missing.first),
                  child: page,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _PrivacyPanel extends StatefulWidget {
  const _PrivacyPanel({
    required this.privacy,
    required this.loadBooks,
    required this.save,
  });

  final AiPrivacy privacy;
  final Future<List<Book>> Function()? loadBooks;
  final _SavePrivacy save;

  @override
  State<_PrivacyPanel> createState() => _PrivacyPanelState();
}

class _PrivacyPanelState extends State<_PrivacyPanel> {
  AiData? _expanded;
  String? _focus;

  // Search results and tool prompts must reveal hidden targets before
  // SettingFocus schedules its scroll. Ordinary edits keep the current row.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final focus = SettingFocus.of(context);
    if (focus == _focus) return;
    _focus = focus;
    final l = L10n.of(context);
    _expanded = AiData.library
        .where(
          (data) =>
              focus == l.dataLabel(data) ||
              focus == l.bookListLabel(data) ||
              AiExtra.values.any(
                (use) => use.data == data && l.extraLabel(use) == focus,
              ),
        )
        .firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final prefs = Prefs();
    return Material(
      type: MaterialType.transparency,
      child: AiPane(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PrivacyOverview(privacy: widget.privacy, save: widget.save),
            AiGroup(
              inset: 60,
              children: [
                for (final data in AiData.values)
                  _PrivacyCategory(
                    data: data,
                    privacy: widget.privacy,
                    save: widget.save,
                    loadBooks: widget.loadBooks,
                    expanded: _expanded == data,
                    onExpand: () => setState(() {
                      _expanded = _expanded == data ? null : data;
                    }),
                  ),
              ],
            ),
            const _PrivacyHelp(),
            if (prefs.hasToolApprovals ||
                prefs.readingAnalysisApprovedScope != null)
              AiGroup(
                title: l.chinese
                    ? '已保存的授权与提醒'
                    : 'Saved approvals and reminders',
                children: [
                  if (prefs.hasToolApprovals)
                    AiRow(
                      l.chinese ? '聊天工具默认批准' : 'Default chat tools',
                      icon: Icons.build_outlined,
                      description: l.chinese ? '重新允许共享后，已批准的工具可再次使用对应数据。' : 'Approved tools regain access when you allow sharing again.',
                      trailing: TextButton(
                        key: const ValueKey('privacy-revoke-tools'),
                        onPressed: () async {
                          if (!await prefs.clearChatTools() &&
                              context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(l.commonError)),
                            );
                          }
                        },
                        child: Text(l.chinese ? '全部撤销' : 'Revoke all'),
                      ),
                    ),
                  if (prefs.readingAnalysisApprovedScope != null)
                    AiRow(
                      l.chinese ? '阅读统计分析发送提醒' : 'Reading analysis reminder',
                      icon: Icons.notifications_none,
                      description: l.chinese
                          ? '已对上次确认的模型和数据范围关闭提醒'
                          : 'Off for the last approved model and data scope',
                      trailing: TextButton(
                        key: const ValueKey('privacy-restore-reminder'),
                        onPressed: () =>
                            prefs.setReadingAnalysisApprovedScope(null),
                        child: Text(l.chinese ? '恢复提醒' : 'Restore'),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
