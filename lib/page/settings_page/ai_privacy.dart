import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader/widgets/settings/settings_section.dart';
import 'package:anx_reader/widgets/settings/settings_tile.dart';
import 'package:anx_reader/widgets/settings/settings_title.dart';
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

  String privacySummary(AiPrivacy privacy) {
    final count = AiData.library.where(privacy.allows).length;
    if (count == 0) {
      if (privacy.canGeneratePrompt) {
        return chinese ? '仅允许 AI 生成提示词' : 'Only prompt generation is on';
      }
      return chinese ? '未允许共享书库数据' : 'Library sharing is off';
    }
    final extras = AiExtra.values.where((e) => AiData.library.contains(e.data));
    final active = extras
        .where(
          (e) =>
              privacy.allows(e.data) && privacy.rule(e.data).uses.contains(e),
        )
        .length;
    final groups = '$count/${AiData.library.length}';
    final uses = '$active/${extras.length}';
    return [
      chinese ? '书库总开关 $groups' : 'Categories $groups',
      chinese ? '扩展权限 $uses' : 'Additional permissions $uses',
      if (AiData.library.any((d) => privacy.rule(d).filtered))
        chinese ? '已限制图书范围' : 'Book filters active',
      if (privacy.canGeneratePrompt)
        chinese ? '提示词生成已开' : 'Prompt generation on',
    ].join(' · ');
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
            l.chinese ? '保存失败，请重试并核对总开关。新授权未生效，关闭的权限仅本次生效。' : 'Save failed. Retry and check the main switch. New access stays off. Revocations apply only until restart.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = Prefs();
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) {
        if (!prefs.savingPrivacy) _display = prefs.aiPrivacy;
        final page = Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: Builder(builder: _settings),
          ),
        );
        if (widget.tools.isEmpty) return page;
        final l = L10n.of(context);
        final missing = widget.tools.expand(_display.toolBlocks).toSet();
        return Column(
          children: [
            _ToolPrivacyStatus(tools: widget.tools, missing: missing),
            Expanded(
              child: SettingFocus(
                label: missing.isEmpty ? '' : l._target(missing.first),
                child: page,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _settings(BuildContext context) {
    final l = L10n.of(context);
    final prefs = Prefs();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final zh = l.chinese;
    return settingsSections(
      sections: [
        CustomSettingsSection(
          child: _PrivacyOverview(privacy: _display, save: _save),
        ),
        for (final item in AiData.library)
          CustomSettingsSection(
            child: _PrivacyCategory(
              data: item,
              privacy: _display,
              save: _save,
              loadBooks: widget.loadBooks,
            ),
          ),
        SettingsSection(
          title: Text(zh ? '提示词' : 'Prompts'),
          tiles: [
            CustomSettingsTile(
              child: SettingFocus.mark(
                context,
                l.dataLabel(AiData.promptTemplate),
                const PromptGenerationConsent(),
              ),
            ),
          ],
        ),
        if (prefs.hasToolApprovals ||
            prefs.readingAnalysisApprovedScope != null)
          SettingsSection(
            title: Text(zh ? '已保存的授权与提醒' : 'Saved approvals and reminders'),
            tiles: [
              if (prefs.hasToolApprovals)
                CustomSettingsTile(
                  child: ListTile(
                    title: Text(zh ? '聊天工具默认批准' : 'Default chat tools'),
                    subtitle: Text(
                      zh ? '重新允许共享后，已批准的工具可再次使用对应数据。' : 'Approved tools regain access when you allow sharing again.',
                    ),
                    trailing: TextButton(
                      onPressed: () async {
                        if (!await prefs.clearChatTools() && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(l.commonError)),
                          );
                        }
                      },
                      child: Text(zh ? '全部撤销' : 'Revoke all'),
                    ),
                  ),
                ),
              if (prefs.readingAnalysisApprovedScope != null)
                const CustomSettingsTile(child: AnalysisReminderTile()),
            ],
          ),
        CustomSettingsSection(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
            child: Text(
              zh
                  ? '开启后沿用已有的自动翻译、摘要和工具设置。关闭不会删除本地数据，也不影响普通聊天。你主动输入、粘贴或录制的内容会按发送操作提交给所选服务。'
                  : 'Features still use their own service choices and tool approvals. Turning access off keeps local data and ordinary chat available. Anything you type, paste or record yourself can still be sent to your chosen service.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class AnalysisReminderTile extends StatelessWidget {
  const AnalysisReminderTile({super.key});
  @override
  Widget build(BuildContext context) {
    final zh = L10n.of(context).chinese;
    final skipped = Prefs().readingAnalysisApprovedScope != null;
    return ListTile(
      leading: const Icon(Icons.privacy_tip_outlined),
      title: Text(zh ? '阅读统计分析发送提醒' : 'Reading analysis reminder'),
      subtitle: Text(
        skipped
            ? (zh
                  ? '已对上次确认的模型和数据范围关闭提醒'
                  : 'Off for the last approved model and data scope')
            : (zh
                  ? '每次发送前确认数据和接收方'
                  : 'Review data and recipient before sending'),
      ),
      trailing: !skipped
          ? null
          : TextButton(
              onPressed: () => Prefs().setReadingAnalysisApprovedScope(null),
              child: Text(zh ? '恢复提醒' : 'Restore'),
            ),
    );
  }
}
