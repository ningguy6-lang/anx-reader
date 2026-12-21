import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai_provider_detail_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_services.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:anx_reader/widgets/ai/model_picker_dialog.dart';
import 'package:anx_reader/widgets/ai/protocol_picker.dart';
import 'package:anx_reader/widgets/ai/provider_picker.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'surface.dart';

class AiModelSettings extends ConsumerWidget {
  const AiModelSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final providers = ref.watch(aiProvidersProvider);
    final registry = ref.read(aiProvidersProvider.notifier);
    final active = registry.getSelectedProvider();
    final image = registry.getDefaultImageModel();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final choose = zh ? '选择供应商' : 'Choose provider';
    final manage = zh ? '管理供应商' : 'Manage providers';

    void manageProviders() => openAiProviderSettings(context);
    void edit({AiProtocol? format, bool keys = false}) =>
        openAiProviderSettings(
          context,
          providerId: active?.id,
          initialProtocol: format,
          showApiKeys: keys,
        );

    bool current() =>
        context.mounted && registry.getSelectedProvider() == active;
    Future<void> selectModel(
      AiProvider account, {
      bool forImage = false,
    }) async {
      bool valid() =>
          context.mounted &&
          (forImage
              ? ModelGateway.resolve(
                      providers: ref.read(aiProvidersProvider),
                      id: account.id,
                    ) ==
                    account
              : current());
      final model = await showModelPickerDialog(
        context: context,
        provider: account,
        currentModel: forImage && image?.account.id == account.id
            ? image!.model
            : account.model,
        confirmLabel: forImage ? l.aiSetDefaultImageModel : l.commonSave,
        isCurrent: valid,
      );
      if (model == null || !valid()) return;
      if (!forImage) {
        if (model != account.model) {
          registry.updateProvider(account.chooseModel(model));
        }
        return;
      }
      final ok = await registry.setDefaultImageModel((
        account: account,
        model: model,
      ));
      if (!ok && context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l.commonError)));
      }
    }

    final service = AiProviderPicker(
      key: const ValueKey('ai-default-service'),
      tooltip: choose,
      selected: active,
      providers: providers,
      onManage: manageProviders,
      onSelected: (id) {
        if (!current() || id == active?.id) return;
        final next = registry.getProviderById(id);
        if (next?.enabled == true) registry.setSelectedProvider(id);
      },
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 14, 4, 14),
        child: Row(
          children: [
            if (active != null)
              AiServiceIcon(active, size: 42)
            else
              CircleAvatar(
                backgroundColor: colors.primaryContainer,
                child: const Icon(Icons.hub_outlined),
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          active?.title ?? choose,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.expand_more_rounded, size: 20),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    active == null
                        ? (zh ? '尚未选择默认服务' : 'No default service')
                        : Uri.tryParse(active.url)?.host ?? '',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    final accountRow = Material(
      color: colors.primary.withValues(alpha: .055),
      child: LayoutBuilder(
        builder: (context, size) {
          final showLabel =
              size.maxWidth >= 420 &&
              MediaQuery.textScalerOf(context).scale(14) < 18;
          return Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: Row(
              children: [
                Expanded(child: service),
                if (active != null) ...[
                  if (active.canSend)
                    if (showLabel)
                      TextButton.icon(
                        key: const ValueKey('ai-test-service'),
                        icon: const Icon(Icons.network_check_rounded, size: 19),
                        onPressed: () => showAiConnectionTest(context, active),
                        label: Text(l.settingsAiProviderTestConnection),
                      )
                    else
                      IconButton(
                        key: const ValueKey('ai-test-service'),
                        tooltip: l.settingsAiProviderTestConnection,
                        onPressed: () => showAiConnectionTest(context, active),
                        icon: const Icon(Icons.network_check_rounded, size: 21),
                      ),
                  IconButton(
                    key: const ValueKey('ai-edit-service'),
                    tooltip: zh ? '编辑地址和密钥' : 'Edit endpoint and keys',
                    onPressed: () => edit(),
                    icon: const Icon(Icons.tune_rounded, size: 21),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );

    final savedImage = Prefs().defaultImageModel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AiGroup(
          title: zh ? '默认对话模型' : 'Default chat model',
          action: SettingFocus.mark(
            context,
            l.settingsAiProviders,
            TextButton.icon(
              key: const ValueKey('ai-manage-providers'),
              onPressed: manageProviders,
              icon: const Icon(Icons.dns_outlined, size: 18),
              label: Text(manage),
            ),
          ),
          children: [
            accountRow,
            if (active == null)
              AiRow(
                l.settingsAiProvidersAdd,
                icon: Icons.add,
                onTap: manageProviders,
              )
            else ...[
              if (!active.hasValidKey ||
                  !active.canSend && active.model.isNotEmpty)
                AiRow(
                  !active.hasValidKey
                      ? (zh ? '配置 API 密钥' : 'Set up API key')
                      : l.settingsAiProviderUrl,
                  key: const ValueKey('ai-setup-service'),
                  icon: Icons.key_outlined,
                  onTap: () => edit(keys: !active.hasValidKey),
                ),
              AiRow(
                zh ? '对话模型' : 'Chat model',
                key: const ValueKey('ai-chat-model'),
                icon: Icons.forum_outlined,
                description: active.model.isEmpty
                    ? l.settingsAiProviderSelectModel
                    : active.model,
                onTap: () => selectModel(active),
              ),
              AiProtocolPicker(
                key: const ValueKey('ai-settings-protocol'),
                selected: active.protocol,
                fixed:
                    active.id == zhipuPreset.id ||
                    active.protocol == AiProtocol.gemini,
                onSelected: (next) {
                  if (current()) edit(format: next);
                },
                builder: (control) => AiRow(
                  zh ? '接口类型' : 'API format',
                  icon: Icons.swap_horiz_rounded,
                  anchor: l.settingsAiProviderProtocol,
                  trailing: control,
                ),
              ),
              if (active.levels.isNotEmpty)
                ThinkingControl(
                  custom: isCustomAiProfile(active.id),
                  model: active.model,
                  levels: active.levels,
                  selected: active.effort,
                  settingsBuilder: (value, pick) => AiRow(
                    l.thinkingTitle,
                    icon: Icons.psychology_alt_outlined,
                    key: const ValueKey('ai-settings-effort'),
                    anchor: l.settingsAiProviderReasoningEffort,
                    onTap: pick,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            value,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.primary,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: colors.outline,
                          size: 21,
                        ),
                      ],
                    ),
                  ),
                  onChanged: (effort) {
                    if (current()) {
                      registry.updateProvider(active.chooseEffort(effort));
                    }
                  },
                ),
            ],
          ],
        ),
        AiGroup(
          children: [
            Row(
              children: [
                Expanded(
                  child: AiProviderPicker(
                    providers: providers,
                    selected: image?.account.copyWith(model: image.model),
                    tooltip: l.aiDefaultImageModel,
                    onSelected: (id) {
                      final provider = registry.getProviderById(id);
                      if (provider?.enabled == true) {
                        selectModel(provider!, forImage: true);
                      }
                    },
                    onManage: manageProviders,
                    child: AiRow(
                      l.aiDefaultImageModel,
                      icon: Icons.image_outlined,
                      description: image != null
                          ? '${image.account.title} · ${image.model}'
                          : savedImage != null
                          ? (zh
                                ? '服务不可用，请重新选择'
                                : 'Service unavailable. Choose again.')
                          : (zh
                                ? '未设置 · 用于生成图书封面'
                                : 'Not set · Used for book covers'),
                      trailing: const Icon(Icons.unfold_more_rounded, size: 20),
                    ),
                  ),
                ),
                if (savedImage != null)
                  IconButton(
                    tooltip: zh ? '取消默认生图模型' : 'Clear image model',
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () async {
                      if (await confirmAiChange(
                            context,
                            zh ? '取消默认生图模型？' : 'Clear the default image model?',
                            l.commonConfirm,
                          ) &&
                          context.mounted &&
                          Prefs().defaultImageModel == savedImage) {
                        final ok = await registry.setDefaultImageModel(null);
                        if (!ok && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text(l.commonError)),
                          );
                        }
                      }
                    },
                  ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}
