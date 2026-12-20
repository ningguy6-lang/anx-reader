import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai_provider_detail_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

class AiProviderListPage extends ConsumerWidget {
  const AiProviderListPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final providers = ref.watch(aiProvidersProvider);
    final selectedId = ref
        .watch(aiProvidersProvider.notifier)
        .getSelectedProvider()
        ?.id;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.settingsAiProviders),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            onPressed: () => _addProvider(context),
            tooltip: l10n.settingsAiProvidersAdd,
          ),
        ],
      ),
      body: ListView.builder(
        itemCount: providers.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Wrap(
                spacing: 12,
                runSpacing: 10,
                children: [
                  if (!providers.any((p) => p.id == zhipuPreset.id))
                    FilledButton.tonalIcon(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => AiProviderDetailPage(
                            providerId: null,
                            preset: zhipuPreset.copyWith(
                              title: l10n.aiZhipuProvider,
                            ),
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.add),
                      label: Text(l10n.aiZhipuProvider),
                    ),
                  for (final protocol in [AiProtocol.openai, AiProtocol.claude])
                    FilledButton.tonalIcon(
                      onPressed: () => _addProvider(context, protocol),
                      icon: const Icon(Icons.add),
                      label: Text(customAiProviderTitle(l10n, protocol)),
                    ),
                ],
              ),
            );
          }
          final provider = providers[index - 1];
          final isSelected = provider.id == selectedId;
          final hasValidKey = provider.hasValidKey;

          return ListTile(
            leading: _buildProviderLogo(provider),
            title: Text(
              provider.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  provider.id == zhipuPreset.id
                      ? provider.model
                      : isCustomAiProfile(provider.id)
                      ? '${provider.protocol == AiProtocol.claude ? 'Claude' : 'OpenAI'} · ${provider.model}'
                      : provider.url.split('?').first,
                  style: Theme.of(context).textTheme.bodySmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (!hasValidKey)
                  Text(
                    l10n.settingsAiProviderNoValidKeys,
                    style: TextTheme.of(context).bodySmall
                        ?.copyWith(color: Theme.of(context).colorScheme.error),
                  ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isSelected)
                  Chip(
                    label: Text(l10n.settingsAiProviderDefault),
                    labelStyle: TextTheme.of(context).labelSmall,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  )
                else
                  TextButton(
                    onPressed: !provider.enabled
                        ? null
                        : () {
                            ref
                                .read(aiProvidersProvider.notifier)
                                .setSelectedProvider(provider.id);
                          },
                    child: Text(l10n.settingsAiProviderSetDefault),
                  ),
                const SizedBox(width: 8),
                Switch(
                  value: provider.enabled,
                  onChanged: (value) {
                    ref
                        .read(aiProvidersProvider.notifier)
                        .toggleProvider(provider.id, value);
                  },
                ),
              ],
            ),
            onTap: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) =>
                      AiProviderDetailPage(providerId: provider.id),
                ),
              );
            },
            onLongPress: provider.isBuiltin
                ? null
                : () => _deleteProvider(context, ref, provider),
          );
        },
      ),
    );
  }

  Widget _buildProviderLogo(AiProvider provider) {
    if (provider.logoAsset != null) {
      return Image.asset(
        provider.logoAsset!,
        width: 32,
        height: 32,
        errorBuilder: (context, error, stackTrace) =>
            _buildFallbackAvatar(provider),
      );
    }
    return _buildFallbackAvatar(provider);
  }

  Widget _buildFallbackAvatar(AiProvider provider) {
    return CircleAvatar(
      child: Text(
        provider.title.isNotEmpty ? provider.title[0].toUpperCase() : '?',
      ),
    );
  }

  Future<void> _addProvider(
    BuildContext context, [
    AiProtocol? protocol,
  ]) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) =>
            AiProviderDetailPage(providerId: null, template: protocol),
      ),
    );
  }

  Future<void> _deleteProvider(
    BuildContext context,
    WidgetRef ref,
    AiProvider provider,
  ) async {
    final l10n = L10n.of(context);
    bool confirmed = false;

    await SmartDialog.show(
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.commonConfirm),
        content: Text(l10n.settingsAiProviderDeleteConfirm),
        actions: [
          TextButton(
            onPressed: () {
              confirmed = false;
              SmartDialog.dismiss();
            },
            child: Text(l10n.commonCancel),
          ),
          TextButton(
            onPressed: () {
              confirmed = true;
              SmartDialog.dismiss();
            },
            child: Text(l10n.commonConfirm),
          ),
        ],
      ),
    );

    if (confirmed && context.mounted) {
      try {
        await ref
            .read(aiProvidersProvider.notifier)
            .deleteProvider(provider.id);
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('无法删除本机密钥，请解锁系统安全存储后重试。')),
          );
        }
      }
    }
  }
}
