import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/service/voice/config.dart';
import 'package:anx_reader/widgets/voice/shortcut_dialog.dart';
import 'package:flutter/material.dart';

Future<void> openVoiceSettings(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('语音输入与助手')),
          body: const VoiceSettings(),
        ),
      ),
    );

class VoiceSettings extends StatefulWidget {
  const VoiceSettings({super.key, this.store = VoiceConfig.device});
  final DeviceStore store;

  static String? get shortcutLabel => Prefs().voiceShortcut?.label;

  @override
  State<VoiceSettings> createState() => _VoiceSettingsState();
}

class _VoiceSettingsState extends State<VoiceSettings> {
  final _key = TextEditingController();
  VoiceConfig _saved = const VoiceConfig();
  SpeechProvider _provider = SpeechProvider.deepseek;
  bool _direct = true;
  bool _busy = true;
  bool _failed = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _busy = true);
    try {
      final saved = await VoiceConfig.load(widget.store);
      if (!mounted) return;
      _saved = saved;
      _provider = saved.provider;
      _direct = saved.useDeepSeekChat;
      _failed = false;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save({bool remove = false}) async {
    final keys = {..._saved.keys};
    final key = _key.text.trim();
    if (remove) {
      keys.remove(_provider);
    } else if (key.isNotEmpty || !keys.containsKey(_provider)) {
      if (!VoiceConfig.validKey(key)) {
        setState(() => _message = '请输入有效的语音 API Key。');
        return;
      }
      keys[_provider] = key;
    }
    final config = VoiceConfig(
      provider: remove && keys.isNotEmpty ? keys.keys.first : _provider,
      keys: keys,
      useDeepSeekChat: _direct,
    );
    setState(() => _busy = true);
    try {
      await config.save(widget.store);
      if (!mounted) return;
      _key.clear();
      _provider = config.provider;
      _saved = config;
      _message = remove ? '已清除该服务的语音密钥。' : '已在本机保存。';
    } catch (_) {
      _message = '无法更新本机安全存储，请解锁系统钥匙串后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final shortcut = VoiceSettings.shortcutLabel;
    final style = Theme.of(context).textTheme;
    final assistantControls = [
      Text('全局语音助手', style: style.titleMedium),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('显示悬浮麦克风'),
        subtitle: const Text('开启后可拖动按钮调整位置。'),
        value: Prefs().showVoiceAssistant,
        onChanged: (v) => setState(() => Prefs().showVoiceAssistant = v),
      ),
      if (shortcut != null)
        ListTile(
          key: const ValueKey('edit-voice-shortcut'),
          contentPadding: EdgeInsets.zero,
          title: const Text('呼出语音助手'),
          subtitle: const Text('点击修改快捷键。隐藏悬浮麦克风后仍可使用。'),
          onTap: () async {
            final current = Prefs().voiceShortcut!;
            final changed = await showDialog<bool>(
              context: context,
              builder: (_) => VoiceShortcutDialog(current: current),
            );
            if (changed == true && mounted) setState(() {});
          },
          trailing: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(shortcut, style: style.labelLarge),
                  const SizedBox(width: 8),
                  const Icon(Icons.edit_outlined, size: 16),
                ],
              ),
            ),
          ),
        ),
    ];
    if (_busy) return const Center(child: CircularProgressIndicator());
    if (_failed) {
      return ListView(
        padding: const EdgeInsets.all(20),
        children: [
          ...assistantControls,
          TextButton(onPressed: _load, child: const Text('读取安全存储失败，点此重试')),
        ],
      );
    }
    final saved = _saved.keys.containsKey(_provider);
    final deepSeek = _provider == SpeechProvider.deepseek;
    return Material(
      color: Colors.transparent,
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (shortcut != null) ...[
            ...assistantControls,
            const Divider(height: 32),
          ],
          Text('语音识别', style: style.titleMedium),
          const SizedBox(height: 8),
          SegmentedButton<SpeechProvider>(
            segments: [
              for (final provider in SpeechProvider.values)
                ButtonSegment(value: provider, label: Text(provider.label)),
            ],
            selected: {_provider},
            onSelectionChanged: (values) => setState(() {
              _key.clear();
              _provider = values.single;
              _message = null;
            }),
          ),
          const SizedBox(height: 12),
          Text(
            deepSeek
                ? '填入 DeepSeek 开放平台的 API Key。说完后整段上传，取消录音不会上传。'
                : '使用火山引擎豆包语音 API Key，需开通流式语音识别 2.0。边说边传，取消后会停止上传。',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _key,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            enableIMEPersonalizedLearning: false,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: '${_provider.label} API Key',
              hintText: saved ? '已保存，留空保持原密钥' : '粘贴 API Key',
              floatingLabelBehavior: FloatingLabelBehavior.always,
            ),
          ),
          if (deepSeek)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('用同一把密钥向 DeepSeek 提问'),
              subtitle: const Text('关闭后，助手使用 AI 设置中的默认模型。'),
              value: _direct,
              onChanged: (v) => setState(() => _direct = v),
            ),
          const SizedBox(height: 12),
          Text(
            '每次最长 2 分钟。音频仅在内存中处理，不写入书库。语音密钥仅保存在本机安全存储中。云端服务可能计费。',
            style: style.bodySmall,
          ),
          const SizedBox(height: 12),
          FilledButton(onPressed: _save, child: const Text('保存并使用')),
          if (saved)
            TextButton(
              onPressed: () => _save(remove: true),
              child: Text('清除本机保存的${_provider.label}密钥'),
            ),
          if (_message != null)
            Text(
              _message!,
              textAlign: TextAlign.center,
              style: style.bodyMedium,
            ),
          const Divider(height: 32),
          if (shortcut == null) ...assistantControls,
          const Text('助手可回答问题、翻译选文，或在确认后调整主题和阅读排版。输入框内的麦克风只填入文字。'),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('管理默认 AI 模型'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AiProviderListPage()),
            ),
          ),
        ],
      ),
    );
  }
}
