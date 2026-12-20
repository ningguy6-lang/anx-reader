part of 'narrate.dart';

class _SpeechConfiguration extends ConsumerWidget {
  const _SpeechConfiguration({super.key, required this.serviceId});
  final String serviceId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = tts_svc.getTtsService(serviceId);
    if (service == tts_svc.TtsService.system) return const SizedBox.shrink();

    final provider = service.provider;
    if (provider is CloudTts) {
      if (SystemDeviceStore.locked) {
        return const Text(SystemDeviceStore.lockedMessage);
      }
      return _SpeechKey(key: ValueKey(serviceId), provider: provider);
    }
    final configItems = provider.getConfigItems(context);
    if (configItems.isEmpty) return const SizedBox.shrink();

    final config = ref.watch(onlineTtsConfigProvider(serviceId));

    return Padding(
      padding: const EdgeInsets.fromLTRB(16.0, 8.0, 16.0, 16.0),
      child: ServiceConfigForm(
        configItems: configItems,
        initialConfig: config,
        onConfigChanged: (newConfig) {
          // Update config for each changed field
          for (var entry in newConfig.entries) {
            ref
                .read(onlineTtsConfigProvider(serviceId).notifier)
                .updateConfig(entry.key, entry.value);
          }
        },
      ),
    );
  }
}

class _SpeechKey extends StatefulWidget {
  const _SpeechKey({super.key, required this.provider});
  final CloudTts provider;
  @override
  State<_SpeechKey> createState() => _SpeechKeyState();
}

class _SpeechKeyState extends State<_SpeechKey> {
  final _input = TextEditingController();
  bool? _saved;
  bool _busy = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _update();
  }

  Future<void> _update({
    bool save = false,
    bool clear = false,
    bool check = false,
  }) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final provider = widget.provider;
      if (save || clear) {
        final value = _input.text;
        await TtsHandler().stop();
        if (save) {
          await provider.saveKey(value);
        } else {
          await provider.clearKey();
        }
        if (mounted) _input.clear();
      }
      _saved = await provider.keyStatus(check: check);
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.ttsCloudNotice, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          TextField(
            controller: _input,
            enabled: !_busy,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: '${widget.provider.getLabel(context)} API Key',
              border: const OutlineInputBorder(),
              hintText: _saved == true ? '••••••••   ${l.commonSaved}' : null,
              helperText: _saved == false && _input.text.isEmpty
                  ? (chinese ? '本机尚未保存密钥' : 'No key saved on this device')
                  : null,
              errorText: _failed ? l.commonError : null,
              suffixIcon: _saved == true
                  ? const Icon(Icons.verified_user_outlined)
                  : null,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton(
                onPressed: _busy || _input.text.trim().isEmpty
                    ? null
                    : () => _update(save: true),
                child: Text(l.commonSave),
              ),
              if (_saved == null)
                TextButton(
                  onPressed: _busy ? null : () => _update(check: true),
                  child: Text(chinese ? '检查已保存的密钥' : 'Check saved key'),
                ),
              if (_saved == true)
                TextButton(
                  onPressed: _busy ? null : () => _update(clear: true),
                  child: Text('${l.commonDelete} API Key'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
