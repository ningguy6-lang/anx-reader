import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai/surface.dart';
import 'package:anx_reader/page/settings_page/ai_provider_detail_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_services.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum _Action { edit, select, remove }

class AiProviderListPage extends ConsumerWidget {
  const AiProviderListPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final accounts = ref.watch(aiProvidersProvider);
    final registry = ref.read(aiProvidersProvider.notifier);
    final selectedId = registry.getSelectedProvider()?.id;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    // The preset stays in its own slot even after it is configured or renamed.
    final saved = registry.getProviderById(zhipuPreset.id);
    final custom = accounts.where(
      (p) => !p.isBuiltin && p.id != zhipuPreset.id,
    );
    final presets = accounts
        .where((p) => p.isBuiltin && p.id != zhipuPreset.id)
        .toList();
    final deepSeek = presets.indexWhere((p) => p.id == 'deepseek');
    presets.insert(
      deepSeek < 0 ? presets.length : deepSeek + 1,
      saved?.copyWith(logoAsset: zhipuPreset.logoAsset) ??
          zhipuPreset.copyWith(title: l.aiZhipuProvider),
    );

    void edit({AiProvider? provider, AiProtocol? template}) {
      final isNew = provider?.id == zhipuPreset.id && saved == null;
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => AiProviderDetailPage(
            providerId: isNew ? null : provider?.id,
            preset: isNew ? provider : null,
            template: template,
          ),
        ),
      );
    }

    Widget row(AiProvider p) {
      final zhipu = p.id == zhipuPreset.id;
      final isNew = zhipu && saved == null;
      final isDefault = p.id == selectedId;
      final canRemove = !p.isBuiltin && !isNew;
      final host = Uri.tryParse(p.url)?.host;
      final detail = zhipu
          ? p.url.split('?').first
          : p.hasValidKey
          ? [p.protocol.label, if (p.model.isNotEmpty) p.model].join(' · ')
          : [
              zh ? '待配置' : 'Set up',
              if (host?.isNotEmpty == true) host!,
            ].join(' · ');
      return Material(
        color: isDefault
            ? colors.primary.withValues(alpha: .06)
            : Colors.transparent,
        child: ListTile(
          key: ValueKey('ai-provider-${p.id}'),
          contentPadding: const EdgeInsetsDirectional.only(start: 14, end: 6),
          horizontalTitleGap: 12,
          leading: AiServiceIcon(p),
          title: Text(p.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          titleTextStyle: theme.textTheme.bodyLarge?.copyWith(
            fontWeight: isDefault ? FontWeight.w700 : FontWeight.w500,
            color: isDefault ? colors.primary : colors.onSurface,
          ),
          subtitleTextStyle: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isDefault)
                Text(
                  l.settingsAiProviderDefault,
                  style: TextStyle(color: colors.primary),
                ),
              Text(detail, overflow: TextOverflow.ellipsis, maxLines: 1),
              if (zhipu && !p.hasValidKey)
                Text(l.settingsAiProviderNoValidKeys),
            ],
          ),
          trailing: isNew
              ? Padding(
                  padding: const EdgeInsetsDirectional.only(end: 10),
                  child: Icon(
                    Icons.chevron_right_rounded,
                    color: colors.outline,
                  ),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      label: p.title,
                      child: Switch(
                        value: p.enabled,
                        onChanged: (value) =>
                            registry.toggleProvider(p.id, value),
                      ),
                    ),
                    PopupMenuButton<_Action>(
                      key: ValueKey('ai-provider-actions-${p.id}'),
                      icon: const Icon(Icons.more_horiz_rounded),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: _Action.edit,
                          child: Text(zh ? '编辑配置' : 'Edit settings'),
                        ),
                        PopupMenuItem(
                          enabled: p.enabled && !isDefault,
                          value: _Action.select,
                          child: Text(
                            isDefault
                                ? l.settingsAiProviderDefault
                                : l.settingsAiProviderSetDefault,
                          ),
                        ),
                        if (canRemove)
                          PopupMenuItem(
                            value: _Action.remove,
                            child: Text(
                              l.commonDelete,
                              style: TextStyle(color: colors.error),
                            ),
                          ),
                      ],
                      onSelected: (action) {
                        switch (action) {
                          case _Action.edit:
                            edit(provider: p);
                          case _Action.select:
                            if (registry.getProviderById(p.id)?.enabled ==
                                true) {
                              registry.setSelectedProvider(p.id);
                            }
                          case _Action.remove:
                            _deleteProvider(context, ref, p);
                        }
                      },
                    ),
                  ],
                ),
          onTap: () => edit(provider: p),
          onLongPress: canRemove
              ? () => _deleteProvider(context, ref, p)
              : null,
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(l.settingsAiProviders)),
      body: SafeArea(
        child: AiPane(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AiHeading(l.settingsAiProvidersAdd),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final protocol in [AiProtocol.openai, AiProtocol.claude])
                    FilledButton.tonalIcon(
                      onPressed: () => edit(template: protocol),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: Text(customAiProviderTitle(l, protocol)),
                    ),
                  TextButton(
                    onPressed: () => edit(),
                    child: Text(zh ? '其他接口' : 'Other formats'),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(4, 10, 4, 4),
                child: Text(
                  zh ? '点名称编辑地址和密钥。关闭开关可在模型列表中隐藏该服务。' : 'Select a provider to edit its endpoint and keys. Turn it off to hide it from the model list.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              if (custom.isNotEmpty)
                AiGroup(
                  title: zh ? '自定义服务' : 'Custom providers',
                  inset: 62,
                  children: custom.map(row).toList(),
                ),
              AiGroup(
                title: zh ? '内置服务' : 'Built-in providers',
                inset: 62,
                children: presets.map(row).toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _deleteProvider(
    BuildContext context,
    WidgetRef ref,
    AiProvider p,
  ) async {
    final l = L10n.of(context);
    if (!await confirmAiChange(
          context,
          l.chinese ? '删除供应商「${p.title}」？' : 'Delete “${p.title}”?',
          l.commonDelete,
        ) ||
        !context.mounted) {
      return;
    }
    try {
      await ref.read(aiProvidersProvider.notifier).deleteProvider(p.id);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              l.chinese ? '删除失败，请检查本机安全存储后重试。' : 'Could not delete this provider. Check secure storage and retry.',
            ),
          ),
        );
      }
    }
  }
}
