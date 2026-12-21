import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/web_answer.dart';
import 'package:anx_reader/widgets/ai/web_search.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/page/settings_page/voice.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/service/voice/assistant.dart';
import 'package:anx_reader/service/voice/config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'file_recognition.dart';
import 'recording.dart';

Future<void> openVoiceAssistant(BuildContext context, {String? excerpt}) {
  final handle =
      ReaderScope.of(context) ??
      ProviderScope.containerOf(
        context,
        listen: false,
      ).read(readerRoutesProvider).current;
  final selection = excerpt ?? handle?.player?.selectedExcerpt;
  handle?.page?.releaseReaderFocusForChrome();
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) {
      final dialog = VoiceAssistantDialog(
        excerpt: selection,
        bookKey: handle?.privacyKey,
        includeExcerpt: excerpt != null,
      );
      return handle == null
          ? dialog
          : ReaderScope(handle: handle, child: dialog);
    },
  );
}

class VoiceAssistantDialog extends ConsumerStatefulWidget {
  const VoiceAssistantDialog({
    super.key,
    this.excerpt,
    this.bookKey,
    this.includeExcerpt = false,
    this.store = VoiceConfig.device,
    this.startListening = true,
  });
  final String? excerpt, bookKey;
  final bool includeExcerpt;
  final DeviceStore store;
  final bool startListening;

  @override
  ConsumerState<VoiceAssistantDialog> createState() =>
      _VoiceAssistantDialogState();
}

class _VoiceAssistantDialogState extends ConsumerState<VoiceAssistantDialog> {
  final _input = TextEditingController();
  VoiceConfig? _voice;
  AssistantChat? _chat;
  bool _recording = false;
  bool _busy = false;
  late bool _include =
      widget.includeExcerpt && Prefs().aiPrivacy.permits(AiData.bookText, widget.bookKey);
  String? _error;
  String? _lastQuestion;
  String? _answer;
  WebAnswer? _webAnswer;
  SearchChoice? _searchChoice;
  SettingChange? _proposal;

  @override
  void initState() {
    super.initState();
    _load(start: widget.startListening);
  }

  Future<void> _load({bool start = false}) async {
    _chat?.close();
    _chat = null;
    _webAnswer = null;
    _searchChoice = null;
    _proposal = null;
    _error = null;
    _answer = null;
    _lastQuestion = null;
    setState(() => _voice = null);
    VoiceConfig config;
    try {
      config = await VoiceConfig.load(widget.store);
    } catch (_) {
      config = const VoiceConfig();
      _error = '无法读取语音设置，请检查本机安全存储。';
    }
    if (!mounted) return;
    final selected = config.directChat
        ? null
        : ref.read(aiProvidersProvider.notifier).getSelectedProvider();
    setState(() {
      _voice = config;
      _chat = AssistantChat.select(config, selected);
      _recording =
          start &&
          config.configured &&
          _chat != null &&
          ModalRoute.of(context)?.isCurrent == true;
    });
  }

  @override
  void dispose() {
    _chat?.close();
    _input.dispose();
    super.dispose();
  }

  Future<void> _settings({bool model = false}) async {
    if (model) {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const AiProviderListPage()),
      );
    } else {
      await openVoiceSettings(context);
    }
    if (mounted) await _load();
  }

  Future<bool> _consent(AssistantChat chat) async {
    if (!Prefs().shouldShowHint(HintKey.aiDataSharingConsent)) return true;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('使用第三方 AI 服务'),
        content: Text(
          '仅将本次问题和你勾选的选文发给 ${chat.label}。'
          '语音服务只接收录音。是否同意使用第三方 AI 服务？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('同意并提问'),
          ),
        ],
      ),
    );
    if (accepted == true) {
      Prefs().setShowHint(HintKey.aiDataSharingConsent, false);
    }
    return accepted == true;
  }

  Future<void> _ask() async {
    final chat = _chat;
    final question = _input.text.trim();
    if (_busy || chat == null || question.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _proposal = null;
    });
    try {
      if (!await _consent(chat) || !mounted) return;
      setState(() {
        _answer = null;
        _webAnswer = null;
        _lastQuestion = question;
      });
      final mode = chat.provider.searchMode(_searchChoice);
      final excerpt = _include ? widget.excerpt : null;
      final result = mode == SearchMode.off
          ? await chat.ask(question, excerpt, bookKey: widget.bookKey)
          : null;
      if (result == null) {
        _webAnswer = await chat.askWeb(question, excerpt, mode, bookKey: widget.bookKey);
      }
      if (!mounted) return;
      if (chat.providerId case final String id) {
        ref
            .read(aiProvidersProvider.notifier)
            .advanceKeyIndex(id, sent: chat.provider);
      }
      _input.clear();
      if (result == null) return;
      _proposal = SettingChange.parse(result);
      if (_proposal == null) {
        _answer = result.contains('"setting"') && result.contains('"value"')
            ? '暂不支持这项调整或数值超出范围，未更改设置。'
            : result;
      }
    } on AiPrivacyDenied catch (error) {
      if (mounted) _error = L10n.of(context).privacyBlocked(error.data);
    } on SearchFailure catch (error) {
      if (mounted) _error = webSearchError(L10n.of(context), error);
    } catch (_) {
      _error = 'AI 没有返回结果，请检查网络、模型和 API Key 后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirm() async {
    final proposal = _proposal;
    if (proposal == null || _busy) return;
    setState(() {
      _busy = true;
      _proposal = null;
    });
    try {
      _answer = await proposal.apply(
        onStyleChanged: () =>
            ReaderScope.of(context)?.player?.changeStyle(null),
      );
    } catch (_) {
      _error = '未能完成调整，请检查设置。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final voice = _voice;
    final chat = _chat;
    final colors = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.graphic_eq_rounded, color: colors.primary),
                  const SizedBox(width: 8),
                  Expanded(child: Text('语音助手', style: style.titleLarge)),
                  if (!_recording &&
                      !_busy &&
                      voice != null &&
                      voice.provider == SpeechProvider.doubao &&
                      voice.configured)
                    IconButton(
                      tooltip: '转写已有音频',
                      icon: const Icon(Icons.audio_file_outlined),
                      onPressed: () => showDoubaoFileRecognition(
                        context,
                        () async => voice.keys[SpeechProvider.doubao],
                        initialMode: voice.doubaoFileMode,
                        onInsert: (text) {
                          if (mounted) insertDictation(_input, text);
                        },
                      ),
                    ),
                  if (voice != null && !_recording && !_busy)
                    IconButton(
                      tooltip: '语音设置',
                      onPressed: _settings,
                      icon: const Icon(Icons.tune_rounded),
                    ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              if (voice == null)
                const LinearProgressIndicator()
              else
                Flexible(
                  child: SingleChildScrollView(
                    reverse: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (chat != null)
                          Text(
                            '仅发送本次问题和勾选的选文给 ${chat.label} · ${Uri.parse(chat.provider.url.trim()).origin}',
                            style: style.bodySmall,
                          )
                        else if (!_recording)
                          TextButton(
                            onPressed: () => _settings(model: true),
                            child: const Text('选择并配置问答模型'),
                          ),
                        if (chat != null)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: WebSearchButton(
                              provider: chat.provider,
                              choice: _searchChoice,
                              enabled: !_busy && !_recording,
                              onChanged: (choice) => setState(() {
                                _proposal = null;
                                _searchChoice = choice;
                              }),
                            ),
                          ),
                        if (widget.excerpt case final String excerpt
                            when excerpt.isNotEmpty)
                          if (!Prefs().aiPrivacy.permits(AiData.bookText, widget.bookKey))
                            AiPrivacyNotice(
                              AiData.bookText,
                              onReturn: () => setState(() => _include = false),
                            )
                          else
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              controlAffinity: ListTileControlAffinity.leading,
                              title: const Text('提问时附上选文'),
                              subtitle: Text(
                                excerpt,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              value: _include,
                              onChanged: _busy
                                  ? null
                                  : (value) {
                                      setState(() => _include = value!);
                                    },
                            ),
                        const SizedBox(height: 16),
                        if (_recording)
                          RecordingPane(
                            config: voice,
                            onCancel: () => setState(() => _recording = false),
                            onResult: (text, ask) {
                              insertDictation(_input, text);
                              setState(() => _recording = false);
                            },
                          )
                        else ...[
                          if (_lastQuestion case final String question)
                            Text(question, style: style.titleMedium)
                          else
                            Text(
                              '试试说“把字号调大一点”，或者“把你好翻译成法语”。',
                              style: style.bodyMedium,
                            ),
                          if (_webAnswer case final WebAnswer answer)
                            WebAnswerView(answer),
                          if (_answer case final String text)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: SelectableText(text),
                            ),
                          if (_proposal case final SettingChange change)
                            Card(
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  children: [
                                    Text(
                                      change.description,
                                      style: style.titleMedium,
                                    ),
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 8,
                                      children: [
                                        TextButton(
                                          onPressed: () => setState(() {
                                            _proposal = null;
                                            _answer = '已保留原设置。';
                                          }),
                                          child: const Text('不修改'),
                                        ),
                                        FilledButton(
                                          onPressed: _confirm,
                                          child: const Text('确认修改'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (_error case final String message)
                            Text(
                              message,
                              style: TextStyle(color: colors.error),
                            ),
                          const SizedBox(height: 16),
                          if (_busy)
                            const LinearProgressIndicator()
                          else ...[
                            if (!voice.configured)
                              OutlinedButton.icon(
                                icon: const Icon(Icons.mic_none_rounded),
                                onPressed: _settings,
                                label: const Text('配置语音输入'),
                              ),
                            if (_include && chat != null)
                              Align(
                                alignment: Alignment.centerLeft,
                                child: ActionChip(
                                  avatar: const Icon(Icons.translate, size: 18),
                                  label: const Text('翻译选文'),
                                  onPressed: () {
                                    insertDictation(
                                      _input,
                                      '请把选文翻译成${Prefs().translateTo.nativeName}。',
                                    );
                                  },
                                ),
                              ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _input,
                              minLines: 1,
                              maxLines: 4,
                              textInputAction: TextInputAction.send,
                              onSubmitted: (_) => _ask(),
                              decoration: InputDecoration(
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(18),
                                ),
                                hintText: _answer == null && _webAnswer == null
                                    ? '输入问题'
                                    : '继续提问',
                                prefixIcon: voice.configured && chat != null
                                    ? IconButton(
                                        tooltip: voice.realtime
                                            ? '边说边转文字'
                                            : '开始说话',
                                        icon: const Icon(
                                          Icons.mic_none_rounded,
                                        ),
                                        onPressed: () {
                                          FocusScope.of(context).unfocus();
                                          setState(() => _recording = true);
                                        },
                                      )
                                    : null,
                                suffixIcon: IconButton(
                                  tooltip: '提问',
                                  icon: const Icon(Icons.send_rounded),
                                  onPressed: chat == null ? null : _ask,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
