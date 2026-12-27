import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai_provider_detail_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_services.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:anx_reader/widgets/ai/model_picker_dialog.dart';
import 'package:anx_reader/widgets/ai/protocol_picker.dart';
import 'package:anx_reader/widgets/ai/provider_picker.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'surface.dart';

class AiModelSettings extends StatelessWidget {
  const AiModelSettings({required this.registry, super.key});
  final AiProviders registry;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final active = registry.getSelectedProvider();
    final image = registry.getDefaultImageModel();
    final savedImage = Prefs().defaultImageModel;
    void manage() => openAiProviderSettings(context);

    void failed() {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            zh
                ? '未能保存，请检查供应商设置后重试。'
                : 'Could not save. Check the provider and try again.',
          ),
        ),
      );
    }

    Future<void> clearImage() async {
      if (!await confirmAiChange(
            context,
            zh ? '取消默认生图模型？' : 'Clear the default image model?',
            l.commonConfirm,
          ) ||
          !context.mounted ||
          Prefs().defaultImageModel != savedImage) {
        return;
      }
      if (!await registry.setDefaultImageModel(null)) failed();
    }

    Future<void> pick({required bool forImage}) async {
      final edit = registry.editDefault(forImage: forImage);
      final choice = await showDefaultModelPicker(
        context: context,
        edit: edit,
        initial: forImage ? image?.account : active,
        onManage: manage,
        onClear: forImage && savedImage != null ? clearImage : null,
      );
      if (!context.mounted || choice == null) return;
      if (!await edit.save(choice)) failed();
    }

    Widget? setup(AiProvider? provider, {bool forImage = false}) {
      if (provider == null || (forImage && provider.id == active?.id)) {
        return null;
      }
      final needsKey = !provider.hasValidKey;
      if (!needsKey && (provider.model.isEmpty || provider.canSend)) {
        return null;
      }
      return TextButton.icon(
        key: ValueKey(forImage ? 'ai-setup-image' : 'ai-setup-service'),
        onPressed: () => openAiProviderSettings(
          context,
          providerId: provider.id,
          showApiKeys: needsKey,
        ),
        icon: Icon(needsKey ? Icons.key_rounded : Icons.link_rounded, size: 17),
        label: Text(
          needsKey ? (zh ? '配置密钥' : 'Set up key') : (zh ? '检查地址' : 'Check URL'),
        ),
      );
    }

    String summary(AiProvider provider, String model) => [
      provider.title,
      model.trim().isEmpty ? l.settingsAiProviderSelectModel : model,
    ].join(' · ');

    return AiGroup(
      title: zh ? '默认模型' : 'Default models',
      inset: 62,
      action: SettingFocus.mark(
        context,
        l.settingsAiProviders,
        TextButton.icon(
          key: const ValueKey('ai-manage-providers'),
          onPressed: manage,
          icon: const ui.AnxLineIcon(ui.AnxGlyph.database, size: 17),
          label: Text(zh ? '管理供应商' : 'Manage providers'),
        ),
      ),
      children: [
        AiSettingLink(
          key: const ValueKey('ai-chat-model'),
          glyph: ui.AnxGlyph.message,
          model: true,
          label: zh ? '对话模型' : 'Chat model',
          anchor: l.settingsAiProviderModel,
          detail: active == null
              ? (zh ? '选择供应商和模型' : 'Choose a provider and model')
              : summary(active, active.model),
          onTap: () => pick(forImage: false),
          action: setup(active),
        ),
        AiSettingLink(
          key: const ValueKey('ai-image-model'),
          glyph: ui.AnxGlyph.picture,
          model: true,
          label: l.aiDefaultImageModel,
          detail: image != null
              ? summary(image.account, image.model)
              : savedImage != null
              ? (zh ? '服务不可用，请重新选择' : 'Service unavailable. Choose again.')
              : (zh ? '未设置 · 用于生成图书封面' : 'Not set · Used for book covers'),
          onTap: () => pick(forImage: true),
          action: setup(image?.account, forImage: true),
        ),
      ],
    );
  }
}

class AiConnectionSettings extends ConsumerWidget {
  const AiConnectionSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = L10n.of(context);
    final zh = l.chinese;
    ref.watch(aiProvidersProvider);
    final registry = ref.read(aiProvidersProvider.notifier);
    final active = registry.getSelectedProvider();
    final title = zh ? '对话服务' : 'Chat service';
    final focus = SettingFocus.of(context);
    if (active == null) {
      return AiGroup(
        title: title,
        children: [
          AiRow(
            l.settingsAiProviders,
            key: const ValueKey('ai-edit-service'),
            icon: Icons.dns_outlined,
            anchor:
                {
                  l.settingsAiProviderProtocol,
                  l.settingsAiProviderUrl,
                  l.settingsAiProviderApiKeys,
                  l.settingsAiProviderReasoningEffort,
                  l.settingsAiProviderTestConnection,
                }.contains(focus)
                ? focus
                : null,
            description: zh
                ? '请先选择默认对话服务'
                : 'Choose a default chat service first',
            onTap: () => openAiProviderSettings(context),
          ),
        ],
      );
    }

    bool current() =>
        context.mounted && registry.getSelectedProvider() == active;
    void edit({AiProtocol? format, bool keys = false}) {
      if (!current()) return;
      openAiProviderSettings(
        context,
        providerId: active.id,
        initialProtocol: format,
        showApiKeys: keys,
      );
    }

    final endpoint = Uri.tryParse(active.url)?.host ?? '';
    return AiGroup(
      title: title,
      children: [
        AiRow(
          zh ? '服务地址与密钥' : 'Endpoint and keys',
          key: const ValueKey('ai-edit-service'),
          icon: Icons.dns_outlined,
          anchor: focus == l.settingsAiProviderApiKeys
              ? focus
              : l.settingsAiProviderUrl,
          description: [
            active.title,
            if (endpoint.isNotEmpty) endpoint,
          ].join(' · '),
          onTap: () => edit(
            keys: focus == l.settingsAiProviderApiKeys || !active.hasValidKey,
          ),
        ),
        AiProtocolPicker(
          key: const ValueKey('ai-settings-protocol'),
          selected: active.protocol,
          fixed:
              active.id == zhipuPreset.id ||
              active.protocol == AiProtocol.gemini,
          onSelected: (format) => edit(format: format),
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
              description: value,
            ),
            onChanged: (effort) {
              if (current()) {
                registry.updateProvider(active.chooseEffort(effort));
              }
            },
          )
        else if (focus == l.settingsAiProviderReasoningEffort)
          AiRow(
            l.thinkingTitle,
            anchor: focus,
            icon: Icons.psychology_alt_outlined,
            description: zh ? '当前模型不支持调整思考强度' : 'Not available for this model',
          ),
        if (active.canSend)
          AiRow(
            l.settingsAiProviderTestConnection,
            key: const ValueKey('ai-test-service'),
            icon: Icons.network_check_rounded,
            description: active.model,
            onTap: () {
              if (current()) showAiConnectionTest(context, active);
            },
          )
        else if (focus == l.settingsAiProviderTestConnection)
          AiRow(
            l.settingsAiProviderTestConnection,
            icon: Icons.network_check_rounded,
            description: zh
                ? '请先配置服务地址、模型和密钥'
                : 'Set up an endpoint, model and key first',
            onTap: () => edit(keys: !active.hasValidKey),
          ),
      ],
    );
  }
}
