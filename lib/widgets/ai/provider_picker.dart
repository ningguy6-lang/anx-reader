import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai_provider_detail_page.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:flutter/material.dart';

Future<void> openAiProviderSettings(
  BuildContext context, {
  String? providerId,
  bool showApiKeys = false,
  AiProtocol? initialProtocol,
}) async {
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => providerId == null
          ? const AiProviderListPage()
          : AiProviderDetailPage(
              providerId: providerId,
              showApiKeys: showApiKeys,
              initialProtocol: initialProtocol,
            ),
    ),
  );
}

/// Shared by chat and AI settings. The caller owns the selection.
class AiProviderPicker extends StatelessWidget {
  const AiProviderPicker({
    super.key,
    required this.providers,
    required this.selected,
    required this.onSelected,
    this.onManage,
    this.title,
    this.showModel = true,
    this.child,
    this.tooltip,
  });

  final List<AiProvider> providers;
  final AiProvider? selected;
  final ValueChanged<String>? onSelected;
  final VoidCallback? onManage;
  final String? title;
  final bool showModel;
  final Widget? child;
  final String? tooltip;

  String _label(AiProvider p) =>
      p.model.trim().isNotEmpty ? '${p.title} · ${p.model.trim()}' : p.title;

  Widget _logo(AiProvider? p) {
    final logo = p?.logoAsset;
    if (logo == null || logo.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: Image.asset(
        logo,
        width: 20,
        height: 20,
        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = selected;
    final labels = L10n.of(context);
    return PopupMenuButton<String>(
      tooltip: tooltip,
      enabled: onSelected != null,
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final p in providers.where((p) => p.enabled))
          PopupMenuItem<String>(
            value: p.id,
            child: Row(
              children: [
                _logo(p),
                Expanded(
                  child: Text(
                    _label(p.id == current?.id ? current! : p),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (p.id == current?.id) const Icon(Icons.check, size: 16),
              ],
            ),
          ),
        if (onManage != null) ...[
          if (providers.any((p) => p.enabled)) const PopupMenuDivider(),
          PopupMenuItem<String>(
            onTap: onManage,
            child: Row(
              children: [
                const Icon(Icons.settings_outlined, size: 18),
                const SizedBox(width: 8),
                Flexible(child: Text(labels.settingsAiProviders)),
              ],
            ),
          ),
        ],
      ],
      child:
          child ??
          (title != null
              ? ListTile(
                  title: Text(title!),
                  subtitle: Text(
                    current == null
                        ? labels.settingsAiProviderSelectModel
                        : showModel
                        ? _label(current)
                        : current.title,
                  ),
                  trailing: const Icon(Icons.expand_more),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _logo(current),
                    Flexible(
                      child: Text(
                        current == null
                            ? labels.settingsAiProviderSelectModel
                            : _label(current),
                        style: Theme.of(context).textTheme.titleSmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(Icons.expand_more, size: 16),
                  ],
                )),
    );
  }
}
