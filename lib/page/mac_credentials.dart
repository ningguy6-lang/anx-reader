import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/custom_ai_keys.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Show the library immediately. Only credential-dependent work waits for macOS.
class MacCredentials extends ConsumerStatefulWidget {
  const MacCredentials({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<MacCredentials> createState() => _MacCredentialsState();
}

class _MacCredentialsState extends ConsumerState<MacCredentials> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final ready = await SystemDeviceStore.openSession();
      if (!mounted) return;
      if (!ready) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('本机密钥未解锁，仍可阅读本地书籍。')));
        return;
      }
      await CustomAiKeys.device.restoreIfNeeded(Prefs().getAiProviders());
      if (mounted) ref.invalidate(aiProvidersProvider);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
