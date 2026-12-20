import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/enums/ai_chat_display_mode.dart';
import 'package:anx_reader/enums/ai_panel_position.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/providers/ai_cache_count.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/providers/user_prompts.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/widgets/ai/selection_prompt_dialog.dart';
import 'package:anx_reader/widgets/ai/provider_picker.dart';
import 'package:anx_reader/widgets/ai/tool_approval.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/ai/model_picker_dialog.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/widgets/common/anx_button.dart';
import 'package:anx_reader/widgets/common/anx_segmented_button.dart';
import 'package:anx_reader/widgets/delete_confirm.dart';
import 'package:anx_reader/widgets/settings/settings_section.dart';
import 'package:anx_reader/widgets/settings/settings_tile.dart';
import 'package:anx_reader/widgets/settings/settings_title.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:anx_reader/utils/toast/common.dart';

Future<void> openDefaultImageSettings(BuildContext context) async {
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (context) {
        final labels = L10n.of(context);
        return Scaffold(
          appBar: AppBar(title: Text(labels.settingsAi)),
          body: SettingFocus(
            label: labels.aiDefaultImageModel,
            child: const AISettings(),
          ),
        );
      },
    ),
  );
}

class AISettings extends ConsumerStatefulWidget {
  const AISettings({super.key});

  @override
  ConsumerState<AISettings> createState() => _AISettingsState();
}

class _AISettingsState extends ConsumerState<AISettings> {
  Future<void> _chooseImageModel(String id) async {
    final registry = ref.read(aiProvidersProvider.notifier);
    final account = ModelGateway.resolve(
      providers: ref.read(aiProvidersProvider),
      id: id,
    );
    if (account == null) return;
    final current = registry.getDefaultImageModel();
    final l = L10n.of(context);
    final model = await showModelPickerDialog(
      context: context,
      provider: account,
      currentModel: current?.account.id == id ? current!.model : account.model,
      confirmLabel: l.aiSetDefaultImageModel,
      isCurrent: () =>
          mounted &&
          ModelGateway.resolve(
                providers: ref.read(aiProvidersProvider),
                id: id,
              ) ==
              account,
    );
    if (!mounted || model == null) return;
    final saved = await registry.setDefaultImageModel((
      account: account,
      model: model,
    ));
    if (mounted && !saved) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l.commonError)));
    }
  }

  // User prompts state
  String? _expandedUserPromptId;
  final Map<String, TextEditingController> _userPromptNameControllers = {};
  final Map<String, TextEditingController> _userPromptContentControllers = {};

  @override
  void dispose() {
    // Clean up user prompt controllers
    for (var controller in _userPromptNameControllers.values) {
      controller.dispose();
    }
    for (var controller in _userPromptContentControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final providers = ref.watch(aiProvidersProvider);
    final image = ref.read(aiProvidersProvider.notifier).getDefaultImageModel();

    List<Map<String, dynamic>> prompts = [
      {
        "identifier": AiPrompts.test,
        "title": l10n.settingsAiPromptTest,
        "variables": ["language_locale"],
      },
      {
        "identifier": AiPrompts.summaryTheChapter,
        "title": l10n.settingsAiPromptSummaryTheChapter,
        "variables": [],
      },
      {
        "identifier": AiPrompts.summaryTheBook,
        "title": l10n.settingsAiPromptSummaryTheBook,
        "variables": [],
      },
      {
        "identifier": AiPrompts.summaryThePreviousContent,
        "title": l10n.settingsAiPromptSummaryThePreviousContent,
        "variables": ["previous_content"],
      },
      {"identifier": AiPrompts.translate, "title": l10n.selectionPrompt},
      {
        "identifier": AiPrompts.fullTextTranslate,
        "title": l10n.settingsAiPromptFullTextTranslate,
        "variables": ["text", "to_locale", "from_locale"],
      },
      {
        "identifier": AiPrompts.mindmap,
        "title": l10n.settingsAiPromptMindmap,
        "variables": [],
      },
      {
        "identifier": AiPrompts.readingAnalysis,
        "title": "阅读统计分析",
        "variables": [],
      },
    ];

    var promptTile = CustomSettingsTile(
      child: ListView.builder(
        physics: const NeverScrollableScrollPhysics(),
        shrinkWrap: true,
        itemCount: prompts.length,
        itemBuilder: (context, index) {
          final identifier = prompts[index]["identifier"] as AiPrompts;
          return SettingsTile.navigation(
            title: Text(prompts[index]["title"]),
            onPressed: (context) async {
              final changed = await editSelectionPrompt(
                context,
                identifier: identifier,
                variables: identifier == AiPrompts.translate
                    ? null
                    : List<String>.from(prompts[index]['variables']),
              );
              if (context.mounted && changed) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(L10n.of(context).commonSaved)),
                );
              }
            },
          );
        },
      ),
    );

    final toolDefs = AiToolRegistry.definitions;
    final enabledToolIds = Prefs().enabledAiToolIds;

    final chat = ModelGateway.resolve(providers: providers);
    final zh = l10n.chinese;
    final toolsTile = CustomSettingsTile(
      child: Column(
        children: [
          ListenableBuilder(
            listenable: Prefs(),
            builder: (context, _) {
              final count = chat == null
                  ? 0
                  : Prefs().approvedChatTools(chat).length;
              return Column(
                children: [
                  ListTile(
                    key: const ValueKey('settings-tool-approvals'),
                    title: Text(zh ? '默认批准的工具' : 'Default tool approvals'),
                    subtitle: Text(
                      chat?.canSend == true
                          ? '${chat!.title} · ${chat.model} · $count / ${enabledToolIds.length}'
                          : (zh ? '请先配置聊天模型' : 'Set up a chat model first'),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: chat == null || !chat.canSend
                        ? null
                        : () => showToolApproval(
                            context,
                            provider: chat,
                            settings: true,
                            isCurrent: () =>
                                mounted &&
                                ref
                                        .read(aiProvidersProvider.notifier)
                                        .getSelectedProvider() ==
                                    chat,
                          ),
                  ),
                  if (Prefs().hasToolApprovals)
                    TextButton(
                      key: const ValueKey('settings-revoke-tools'),
                      onPressed: () async {
                        if (!await Prefs().clearChatTools() &&
                            context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(l10n.commonError)),
                          );
                        }
                      },
                      child: Text(
                        zh ? '撤销所有模型的默认批准' : 'Revoke defaults for all models',
                      ),
                    ),
                  const Divider(),
                ],
              );
            },
          ),
          for (final tool in toolDefs)
            SettingsTile.switchTile(
              initialValue: enabledToolIds.contains(tool.id),
              onToggle: (value) {
                final next = Set<String>.from(enabledToolIds);
                if (value) {
                  next.add(tool.id);
                } else {
                  next.remove(tool.id);
                }
                Prefs().enabledAiToolIds = next.toList();
                setState(() {});
              },
              title: Text(tool.displayName(l10n)),
              description: Text(tool.description(l10n)),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () {
                Prefs().resetEnabledAiTools();
                setState(() {});
              },
              child: Text(l10n.commonReset),
            ),
          ),
        ],
      ),
    );

    return settingsSections(
      sections: [
        SettingsSection(
          title: Text(L10n.of(context).settingsAiServices),
          tiles: [
            SettingsTile.navigation(
              title: Text(l10n.settingsAiProviders),
              description: _buildProviderDescription(),
              onPressed: (context) {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const AiProviderListPage(),
                  ),
                );
              },
            ),
            CustomSettingsTile(
              child: SettingFocus.mark(
                context,
                l10n.aiDefaultImageModel,
                AiProviderPicker(
                  title: l10n.aiDefaultImageModel,
                  providers: providers,
                  selected: image?.account.copyWith(model: image.model),
                  onSelected: _chooseImageModel,
                  onManage: () => openAiProviderSettings(context),
                ),
              ),
            ),
            CustomSettingsTile(
              child: SettingFocus.mark(
                context,
                L10n.of(context).settingsAiRpm,
                _AiRpmTile(setState: () => setState(() {})),
              ),
            ),
            CustomSettingsTile(
              child: ListenableBuilder(
                listenable: Prefs(),
                builder: (context, _) => SettingFocus.mark(
                  context,
                  '阅读统计分析发送提醒',
                  ListTile(
                    leading: const Icon(Icons.privacy_tip_outlined),
                    title: const Text('阅读统计分析发送提醒'),
                    subtitle: Text(
                      Prefs().readingAnalysisApprovedScope == null
                          ? '每次发送前确认数据和接收方'
                          : '已对上次确认的模型和数据范围关闭提醒',
                    ),
                    trailing: Prefs().readingAnalysisApprovedScope == null
                        ? null
                        : TextButton(
                            onPressed: () =>
                                Prefs().setReadingAnalysisApprovedScope(null),
                            child: const Text('恢复提醒'),
                          ),
                  ),
                ),
              ),
            ),
            // SettingsTile.navigation(
            //   leading: const Icon(Icons.chat),
            //   title: Text(L10n.of(context).aiChat),
            //   onPressed: (context) {
            //     Navigator.push(
            //       context,
            //       CupertinoPageRoute(
            //         builder: (context) => const AiChatPage(),
            //       ),
            //     );
            //   },
            // ),
          ],
        ),
        SettingsSection(
          title: Text(L10n.of(context).settingsAiChatDisplay),
          tiles: [
            aiChatDisplayModeTile(),
            if (Prefs().aiChatDisplayMode != AiChatDisplayMode.popup)
              aiPanelPositionTile(),
          ],
        ),
        SettingsSection(
          title: Text(L10n.of(context).settingsAiPrompt),
          tiles: [promptTile],
        ),
        SettingsSection(
          title: Text(L10n.of(context).settingsAiUserPrompts),
          tiles: [userPromptsTile()],
        ),
        SettingsSection(title: Text(l10n.settingsAiTools), tiles: [toolsTile]),
        SettingsSection(
          title: Text(L10n.of(context).settingsAiCache),
          tiles: [
            CustomSettingsTile(
              child: ListTile(
                title: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(L10n.of(context).settingsAiCacheSize),
                    Text(
                      L10n.of(context).settingsAiCacheCurrentSize(
                        ref
                            .watch(aiCacheCountProvider)
                            .when(
                              data: (value) => value,
                              loading: () => 0,
                              error: (error, stack) => 0,
                            ),
                      ),
                    ),
                  ],
                ),
                subtitle: Row(
                  children: [
                    Text(Prefs().maxAiCacheCount.toString()),
                    Expanded(
                      child: Slider(
                        value: Prefs().maxAiCacheCount.toDouble(),
                        min: 0,
                        max: 1000,
                        divisions: 100,
                        label: Prefs().maxAiCacheCount.toString(),
                        onChanged: (value) {
                          Prefs().maxAiCacheCount = value.toInt();
                          setState(() {});
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SettingsTile.navigation(
              title: Text(L10n.of(context).settingsAiCacheClear),
              onPressed: (context) {
                SmartDialog.show(
                  builder: (context) => AlertDialog(
                    title: Text(L10n.of(context).commonConfirm),
                    actions: [
                      TextButton(
                        onPressed: () {
                          SmartDialog.dismiss();
                        },
                        child: Text(L10n.of(context).commonCancel),
                      ),
                      TextButton(
                        onPressed: () {
                          ref.read(aiCacheCountProvider.notifier).clearCache();
                          SmartDialog.dismiss();
                        },
                        child: Text(L10n.of(context).commonConfirm),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ],
    );
  }

  // Build description showing current selected provider
  Widget? _buildProviderDescription() {
    final provider = ref
        .read(aiProvidersProvider.notifier)
        .getSelectedProvider();
    if (provider == null) {
      return null;
    }
    return Text(provider.title);
  }

  // AI chat display mode configuration
  AbstractSettingsTile aiChatDisplayModeTile() {
    final l10n = L10n.of(context);
    return CustomSettingsTile(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.settingsAiChatDisplayMode,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: AnxSegmentedButton<AiChatDisplayMode>(
                    segments: [
                      SegmentButtonItem(
                        value: AiChatDisplayMode.adaptive,
                        label: l10n.settingsAiChatDisplayModeAdaptive,
                        icon: const Icon(Icons.auto_awesome, size: 18),
                      ),
                      SegmentButtonItem(
                        value: AiChatDisplayMode.split,
                        label: l10n.settingsAiChatDisplayModeSplit,
                        icon: const Icon(Icons.splitscreen, size: 18),
                      ),
                      SegmentButtonItem(
                        value: AiChatDisplayMode.popup,
                        label: l10n.settingsAiChatDisplayModePopup,
                        icon: const Icon(Icons.open_in_new, size: 18),
                      ),
                    ],
                    selected: {Prefs().aiChatDisplayMode},
                    onSelectionChanged: (Set<AiChatDisplayMode> selected) {
                      if (selected.isNotEmpty) {
                        Prefs().aiChatDisplayMode = selected.first;
                        setState(() {});
                      }
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // AI panel position configuration (only shown when not in popup mode)
  AbstractSettingsTile aiPanelPositionTile() {
    final l10n = L10n.of(context);
    return CustomSettingsTile(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.settingsAiPanelPosition,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: AnxSegmentedButton<AiPanelPositionEnum>(
                    segments: [
                      SegmentButtonItem(
                        value: AiPanelPositionEnum.bottom,
                        label: l10n.settingsAiPanelPositionBottom,
                        icon: const Icon(Icons.vertical_align_bottom, size: 18),
                      ),
                      SegmentButtonItem(
                        value: AiPanelPositionEnum.right,
                        label: l10n.settingsAiPanelPositionRight,
                        icon: const Icon(Icons.border_right, size: 18),
                      ),
                    ],
                    selected: {Prefs().aiPanelPosition},
                    onSelectionChanged: (Set<AiPanelPositionEnum> selected) {
                      if (selected.isNotEmpty) {
                        Prefs().aiPanelPosition = selected.first;
                        setState(() {});
                      }
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // User prompts management methods
  AbstractSettingsTile userPromptsTile() {
    final userPrompts = ref.watch(userPromptsProvider);
    ref.read(userPromptsProvider.notifier);

    return CustomSettingsTile(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top button and hint
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: double.infinity,
                  child: AnxButton(
                    onPressed: _showAddPromptDialog,
                    child: Text(L10n.of(context).settingsAiUserPromptsAdd),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Icon(
                      Icons.info_outline,
                      size: 16,
                      color: Colors.grey,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        L10n.of(context).settingsAiUserPromptsHint,
                        style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Prompts list
          if (userPrompts.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Center(
                child: Text(
                  L10n.of(context).settingsAiUserPromptsEmpty,
                  style: TextStyle(color: Colors.grey[600]),
                ),
              ),
            )
          else
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: userPrompts.length,
              itemBuilder: (context, index) {
                final prompt = userPrompts[index];
                final isExpanded = _expandedUserPromptId == prompt.id;

                return _buildUserPromptItem(
                  prompt,
                  isExpanded,
                  index,
                  userPrompts.length,
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildUserPromptItem(
    prompt,
    bool isExpanded,
    int index,
    int totalCount,
  ) {
    final notifier = ref.read(userPromptsProvider.notifier);

    // Initialize controllers
    _userPromptNameControllers.putIfAbsent(
      prompt.id,
      () => TextEditingController(text: prompt.name),
    );
    _userPromptContentControllers.putIfAbsent(
      prompt.id,
      () => TextEditingController(text: prompt.content),
    );

    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeInOut,
      alignment: Alignment.topCenter,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          border: Border.all(color: Colors.grey.withAlpha(100)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Title row: Switch + Name + Action buttons
            Row(
              children: [
                Switch(
                  value: prompt.enabled,
                  onChanged: (_) {
                    notifier.toggleEnabled(prompt.id);
                  },
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    prompt.name,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),

                // Edit button
                IconButton(
                  icon: Icon(isExpanded ? Icons.expand_less : Icons.edit),
                  onPressed: () {
                    setState(() {
                      _expandedUserPromptId = isExpanded ? null : prompt.id;
                    });
                  },
                  tooltip: L10n.of(context).commonEdit,
                ),

                // Move up button
                IconButton(
                  icon: const Icon(Icons.arrow_upward, size: 20),
                  onPressed: index > 0
                      ? () => notifier.movePrompt(prompt.id, true)
                      : null,
                ),

                // Move down button
                IconButton(
                  icon: const Icon(Icons.arrow_downward, size: 20),
                  onPressed: index < totalCount - 1
                      ? () => notifier.movePrompt(prompt.id, false)
                      : null,
                ),
              ],
            ),

            // Expanded edit area
            if (isExpanded) ...[
              const Divider(height: 16),
              _buildEditForm(prompt),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEditForm(prompt) {
    final notifier = ref.read(userPromptsProvider.notifier);
    final nameController = _userPromptNameControllers[prompt.id]!;
    final contentController = _userPromptContentControllers[prompt.id]!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Name input
        TextField(
          controller: nameController,
          decoration: InputDecoration(
            labelText: L10n.of(context).settingsAiUserPromptsName,
            border: const OutlineInputBorder(),
          ),
          maxLength: 50,
        ),
        const SizedBox(height: 12),

        // Content input
        TextField(
          controller: contentController,
          decoration: InputDecoration(
            labelText: L10n.of(context).settingsAiUserPromptsContent,
            border: const OutlineInputBorder(),
            alignLabelWithHint: true,
          ),
          maxLines: 8,
          minLines: 5,
          maxLength: 2000,
        ),
        const SizedBox(height: 12),

        // Action buttons
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            // Delete button (uses default L10n text)
            DeleteConfirm(
              delete: () {
                notifier.deletePrompt(prompt.id);
                _userPromptNameControllers.remove(prompt.id)?.dispose();
                _userPromptContentControllers.remove(prompt.id)?.dispose();
                setState(() {
                  _expandedUserPromptId = null;
                });
              },
              useTextButton: true,
            ),

            // Save button
            TextButton(
              onPressed: () {
                final name = nameController.text.trim();
                final content = contentController.text.trim();

                if (name.isEmpty || content.isEmpty) {
                  AnxToast.show(L10n.of(context).commonInputCannotBeEmpty);
                  return;
                }

                final updatedPrompt = prompt.copyWith(
                  name: name,
                  content: content,
                );
                notifier.updatePrompt(updatedPrompt);

                setState(() {
                  _expandedUserPromptId = null;
                });

                AnxToast.show(L10n.of(context).commonSaveSuccess);
              },
              child: Text(L10n.of(context).commonSave),
            ),
          ],
        ),
      ],
    );
  }

  void _showAddPromptDialog() {
    final notifier = ref.read(userPromptsProvider.notifier);
    final nameController = TextEditingController();
    final contentController = TextEditingController();

    SmartDialog.show(
      builder: (context) => AlertDialog(
        title: Text(L10n.of(context).settingsAiUserPromptsAdd),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                decoration: InputDecoration(
                  labelText: L10n.of(context).settingsAiUserPromptsName,
                  border: const OutlineInputBorder(),
                ),
                maxLength: 50,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: contentController,
                decoration: InputDecoration(
                  labelText: L10n.of(context).settingsAiUserPromptsContent,
                  border: const OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
                maxLines: 8,
                minLines: 5,
                maxLength: 2000,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              SmartDialog.dismiss();
              nameController.dispose();
              contentController.dispose();
            },
            child: Text(L10n.of(context).commonCancel),
          ),
          TextButton(
            onPressed: () {
              final name = nameController.text.trim();
              final content = contentController.text.trim();

              if (name.isEmpty || content.isEmpty) {
                AnxToast.show(L10n.of(context).commonInputCannotBeEmpty);
                return;
              }

              notifier.addPrompt(name: name, content: content);

              SmartDialog.dismiss();
              nameController.dispose();
              contentController.dispose();

              AnxToast.show(L10n.of(context).commonAddSuccess);
            },
            child: Text(L10n.of(context).commonConfirm),
          ),
        ],
      ),
    );
  }
}

class _AiRpmTile extends StatefulWidget {
  const _AiRpmTile({required this.setState});

  final VoidCallback setState;

  @override
  State<_AiRpmTile> createState() => _AiRpmTileState();
}

class _AiRpmTileState extends State<_AiRpmTile> {
  late TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    final rpm = Prefs().aiRpm;
    _controller = TextEditingController(text: rpm == 0 ? '' : rpm.toString());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return ListTile(
      title: Text(l10n.settingsAiRpm),
      subtitle: Text(
        l10n.settingsAiRpmTip,
        style: TextStyle(fontSize: 12, color: Colors.grey[600]),
      ),
      trailing: SizedBox(
        width: 80,
        child: TextField(
          controller: _controller,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          textAlign: TextAlign.center,
          decoration: const InputDecoration(
            hintText: '0',
            border: OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            isDense: true,
          ),
          onChanged: (value) {
            Prefs().aiRpm = int.tryParse(value) ?? 0;
            widget.setState();
          },
        ),
      ),
    );
  }
}
