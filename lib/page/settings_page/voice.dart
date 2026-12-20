import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/service/voice/config.dart';
import 'package:anx_reader/widgets/voice/file_recognition.dart';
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
  VoiceOverview _saved = const VoiceConfig().overview;
  SpeechProvider _provider = SpeechProvider.deepseek;
  bool _direct = true;
  SpeechMode _doubaoMode = SpeechMode.recorded;
  DoubaoFileMode _doubaoFileMode = DoubaoFileMode.standard;
  bool _needsAccess = false;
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

  Future<void> _load({bool edit = false}) async {
    setState(() => _busy = true);
    try {
      final saved = await VoiceConfig.settings(widget.store, edit: edit);
      if (!mounted) return;
      _needsAccess = saved == null;
      if (saved == null) return;
      _saved = saved;
      _provider = saved.provider;
      _direct = saved.useDeepSeekChat;
      _doubaoMode = saved.doubaoMode;
      _doubaoFileMode = saved.doubaoFileMode;
      _failed = false;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save({bool remove = false}) async {
    if (_busy || _needsAccess) return;
    final key = _key.text.trim();
    if (!remove &&
        (key.isNotEmpty || !_saved.saved.contains(_provider)) &&
        !VoiceConfig.validKey(key)) {
      setState(() => _message = '请输入有效的语音 API Key。');
      return;
    }
    setState(() => _busy = true);
    try {
      final current = await VoiceConfig.load(widget.store);
      if (!mounted) return;
      final keys = {...current.keys};
      if (remove) {
        keys.remove(_provider);
      } else if (key.isNotEmpty) {
        keys[_provider] = key;
      } else if (!keys.containsKey(_provider)) {
        _saved = current.overview;
        _message = '本机密钥已变动，请重新输入。';
        return;
      }
      final config = VoiceConfig(
        provider: remove && keys.isNotEmpty ? keys.keys.first : _provider,
        keys: keys,
        useDeepSeekChat: _direct,
        doubaoMode: _doubaoMode,
        doubaoFileMode: _doubaoFileMode,
      );
      await config.save(widget.store);
      if (!mounted) return;
      _key.clear();
      _provider = config.provider;
      _saved = config.overview;
      _message = remove ? '已清除该服务的语音密钥。' : '已在本机保存。';
    } catch (_) {
      _message = '无法更新本机安全存储，请解锁系统钥匙串后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _files() async {
    if (_busy) return;
    if (_key.text.isNotEmpty) {
      setState(() => _message = '请先保存刚输入的豆包 API Key。');
      return;
    }
    if (!_needsAccess && !_saved.saved.contains(SpeechProvider.doubao)) {
      setState(() => _message = '请先填写并保存豆包 API Key。');
      return;
    }
    final store = widget.store;
    await showDoubaoFileRecognition(context, () async {
      final config = await VoiceConfig.load(store);
      return config.keys[SpeechProvider.doubao];
    }, initialMode: _doubaoFileMode);
    if (mounted && _needsAccess) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final shortcut = VoiceSettings.shortcutLabel;
    final style = Theme.of(context).textTheme;
    final assistantControls = [
      Text('全局语音助手', style: style.titleMedium),
      SettingFocus.mark(
        context,
        '显示悬浮麦克风',
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('显示悬浮麦克风'),
          subtitle: const Text('开启后可拖动按钮调整位置。'),
          value: Prefs().showVoiceAssistant,
          onChanged: (v) => setState(() => Prefs().showVoiceAssistant = v),
        ),
      ),
      if (shortcut != null)
        SettingFocus.mark(
          context,
          '呼出语音助手',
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
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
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
        ),
    ];
    if (_busy) return const Center(child: CircularProgressIndicator());
    final fileButton = SettingFocus.mark(
      context,
      '已有音频转写',
      TextButton.icon(
        onPressed: _files,
        icon: const Icon(Icons.audio_file_outlined),
        label: const Text('用豆包转写已有音频或链接'),
      ),
    );
    if ((_needsAccess || _failed) && SystemDeviceStore.locked) {
      return settingsList(
        context,
        children: [
          ...assistantControls,
          const Text(SystemDeviceStore.lockedMessage),
        ],
      );
    }
    if (_failed || _needsAccess) {
      return settingsList(
        context,
        padding: const EdgeInsets.all(20),
        children: [
          ...assistantControls,
          const Divider(height: 32),
          if (!_failed) const Text('查看或配置语音服务时，macOS 可能会请求钥匙串授权。'),
          SettingFocus.mark(
            context,
            switch (SettingFocus.of(context)) {
              '语音识别' || '转写方式' || '语音 API Key' => SettingFocus.of(context),
              _ => null,
            },
            TextButton(
              onPressed: () => _load(edit: true),
              child: Text(_failed ? '读取安全存储失败，点此重试' : '读取并编辑语音设置'),
            ),
          ),
          if (!_failed) fileButton,
          if (_message != null) Text(_message!),
        ],
      );
    }
    final saved = _saved.saved.contains(_provider);
    final deepSeek = _provider == SpeechProvider.deepseek;
    return Material(
      color: Colors.transparent,
      child: settingsList(
        context,
        padding: const EdgeInsets.all(20),
        children: [
          if (shortcut != null) ...[
            ...assistantControls,
            const Divider(height: 32),
          ],
          Text('语音识别', style: style.titleMedium),
          const SizedBox(height: 8),
          SettingFocus.mark(
            context,
            deepSeek &&
                    const {'转写方式', '已有音频转写'}.contains(SettingFocus.of(context))
                ? SettingFocus.of(context)
                : '语音识别',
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
          ),
          const SizedBox(height: 12),
          if (!deepSeek) ...[
            SettingFocus.mark(
              context,
              '转写方式',
              SegmentedButton<SpeechMode>(
                showSelectedIcon: false,
                segments: [
                  for (final mode in SpeechMode.values)
                    ButtonSegment(value: mode, label: Text(mode.label)),
                ],
                selected: {_doubaoMode},
                onSelectionChanged: (values) => setState(() {
                  _doubaoMode = values.single;
                  _message = null;
                }),
              ),
            ),
            if (_doubaoMode == SpeechMode.recorded)
              DoubaoFileModePicker(
                mode: _doubaoFileMode,
                onChanged: (mode) => setState(() {
                  _doubaoFileMode = mode;
                  _message = null;
                }),
              ),
            const SizedBox(height: 8),
          ],
          Text(
            deepSeek
                ? 'DeepSeek 支持录完转文字。对着麦克风说话，停止并确认后发送整段录音。'
                : _doubaoMode == SpeechMode.realtime
                ? '开始后，麦克风录音会实时发送给豆包，边说边显示文字。需开通流式语音识别 2.0。'
                : _doubaoFileMode == DoubaoFileMode.standard
                ? '停止并确认后，将整段录音直接发给豆包，自动查询转写结果。无需音频链接。'
                : '停止并确认后，将整段录音直接发给豆包，一次请求返回文字。需单独开通极速版。',
          ),
          const SizedBox(height: 16),
          SettingFocus.mark(
            context,
            '语音 API Key',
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
            '每次最长 2 分钟。录音只在本机内存中暂存，密钥保存在本机安全存储中。云端识别可能计费。',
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
          if (!deepSeek) Center(child: fileButton),
          const Divider(height: 32),
          if (shortcut == null) ...assistantControls,
          const Text('助手可回答问题、翻译选文，或在确认后调整主题和阅读排版。转文字需发送录音给所选语音服务，识别结果只填入草稿。'),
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
