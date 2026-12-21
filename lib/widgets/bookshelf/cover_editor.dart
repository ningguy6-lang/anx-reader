import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/page/settings_page/ai.dart';
import 'package:anx_reader/service/ai/ai_services.dart';
import 'package:anx_reader/widgets/ai/provider_picker.dart'
    show openAiProviderSettings;
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/cover_generation.dart';
import 'package:anx_reader/service/ai/cover_options.dart';
import 'package:anx_reader/widgets/bookshelf/cover_parameters.dart';
import 'package:anx_reader/service/book_cover.dart';
import 'package:anx_reader/service/vault/transport.dart' show VaultFailure;
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/widgets/bookshelf/book_cover.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

Future<File?> _pickCover() async {
  final selection = await FilePicker.platform.pickFiles(
    type: FileType.image,
    allowMultiple: false,
    withData: false,
  );
  if (selection == null) return null;
  final path = selection.files.single.path;
  if (path == null) throw const CoverError('无法打开图片，请先下载到本机。');
  return File(path);
}

class CoverEditor extends ConsumerStatefulWidget {
  const CoverEditor({
    super.key,
    required this.book,
    required this.onApply,
    this.pickCover = _pickCover,
    this.clientFactory,
  });

  final Book book;
  final Future<void> Function(PreparedCover) onApply;
  final Future<File?> Function() pickCover;
  final http.Client Function()? clientFactory;

  @override
  ConsumerState<CoverEditor> createState() => _CoverEditorState();
}

class _CoverEditorState extends ConsumerState<CoverEditor> {
  late final _includesBookInfo = Prefs().aiPrivacy.permits(AiData.readingInfo, widget.book.privacyKey);
  late final _prompt = TextEditingController(
    text: _includesBookInfo
        ? coverPrompt(widget.book.title, widget.book.author)
        : '设计一张图书封面，画面铺满，正视平面设计，不要书本样机或边框。',
  );
  final _scroll = ScrollController();
  bool _ai = false, _picking = false, _saving = false, _closed = false;
  CoverOptions _options = const CoverOptions();
  PreparedCover? _local, _generated, _partial;
  PreparedCover? get _preview => _ai ? _generated : _local;
  String? _error;
  CoverGeneration? _request;
  bool get _busy => _picking || _saving || _request != null;

  Future<void> _settings({String? providerId}) async {
    if (_closed || _busy) return;
    FocusScope.of(context).unfocus();
    if (providerId == null) {
      await openDefaultImageSettings(context);
    } else {
      await openAiProviderSettings(
        context,
        providerId: providerId,
        showApiKeys: true,
      );
    }
    if (mounted && !_closed) setState(() => _error = null);
  }

  void _close() {
    _closed = true;
    _request?.close();
    _request = null;
  }

  @override
  void dispose() {
    _close();
    _scroll.dispose();
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    if (_busy || _closed) return;
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final file = await widget.pickCover();
      if (file == null || _closed) return;
      final image = await PreparedCover.fromFile(file);
      if (!_closed) {
        _local = image;
        _revealPreview();
      }
    } catch (error) {
      _error = error is CoverError ? error.message : '无法打开图片，请检查文件读取权限。';
    } finally {
      if (!_closed) setState(() => _picking = false);
    }
  }

  void _stop() {
    _request?.close();
    setState(() {
      _request = null;
      _partial = null;
      _error = '已停止等待。已发出的请求可能仍会计费。';
    });
  }

  void _revealPreview() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _generate(ImageModelSelection selection) async {
    if (_busy || _closed) return;
    final registry = ref.read(aiProvidersProvider.notifier);
    const changed = '默认生图模型或服务设置已变更，请核对后再生成。';
    if (registry.getDefaultImageModel() != selection) {
      setState(() => _error = changed);
      return;
    }
    FocusScope.of(context).unfocus();
    final CoverDestination destination;
    try {
      destination = CoverDestination(selection.account);
    } on CoverError catch (error) {
      setState(() => _error = error.message);
      return;
    }
    final request = CoverGeneration(
      destination,
      transport: widget.clientFactory?.call(),
    );
    setState(() {
      _request = request;
      _error = null;
    });
    bool active() =>
        !_closed &&
        _request == request &&
        registry.getDefaultImageModel() == selection;
    try {
      final image = await request.generate(
        prompt: _prompt.text,
        includesBookInfo: _includesBookInfo,
        bookKey: widget.book.privacyKey,
        model: selection.model,
        options: _options,
        onPartialImage: (preview) {
          if (!active()) return;
          final first = _partial == null;
          setState(() => _partial = preview);
          if (first) _revealPreview();
        },
        active: active,
      );
      if (!active()) {
        if (!_closed && _request == request) _error = changed;
        return;
      }
      _generated = image;
      _revealPreview();
      registry.advanceKeyIndex(selection.account.id, sent: selection.account);
    } on AiPrivacyDenied catch (error) {
      if (mounted) _error = L10n.of(context).privacyBlocked(error.data);
    } catch (error) {
      if (!_closed && _request == request) {
        _error = !active()
            ? changed
            : error is CoverError
            ? error.message
            : '生成封面失败，请检查生图服务。';
      }
    } finally {
      request.close();
      if (!_closed && _request == request) {
        setState(() {
          _request = null;
          _partial = null;
        });
      }
    }
  }

  Future<void> _apply() async {
    final cover = _preview;
    if (_busy || _closed || cover == null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onApply(cover);
      if (!mounted || _closed) return;
      _close();
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted || _closed) return;
      setState(() {
        _saving = false;
        _error = error is VaultFailure ? error.reason : '封面保存失败，请检查磁盘空间和写入权限。';
      });
    }
  }

  void _zoom(PreparedCover cover) {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: Colors.black87,
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            InteractiveViewer(
              maxScale: 6,
              child: Image.memory(cover.png, fit: BoxFit.contain),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton.filledTonal(
                tooltip: '关闭预览',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _art(double width) {
    final cover = _partial ?? _preview;
    final height = width * 230 / 160;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(9),
            boxShadow: const [
              BoxShadow(
                blurRadius: 14,
                offset: Offset(0, 5),
                color: Color(0x22000000),
              ),
            ],
          ),
          child: cover == null
              ? BookCover(book: widget.book, width: width, height: height)
              : ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: Tooltip(
                    message: '放大预览',
                    child: InkWell(
                      onTap: () => _zoom(cover),
                      child: Image.memory(
                        cover.png,
                        key: const ValueKey('new-cover-preview'),
                        width: width,
                        height: height,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 10),
        Text(
          _partial != null
              ? '生成中 · 预览图'
              : cover == null
              ? '当前封面'
              : '新封面预览',
          style: Theme.of(context).textTheme.labelMedium,
        ),
      ],
    );
  }

  Widget _localControls() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      OutlinedButton.icon(
        onPressed: _busy ? null : _pick,
        icon: const Icon(Icons.add_photo_alternate_outlined),
        label: Text(_local == null ? '选择本机图片' : '重新选择图片'),
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
      ),
      const SizedBox(height: 12),
      Text(
        '推荐 2:3 竖版图片，最大 32 MB。只替换书架封面，原书文件保持不变。',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ],
  );

  Widget _aiControls(ImageModelSelection? selection) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall;
    final labels = L10n.of(context);
    final account = selection?.account;
    final uri = account == null ? null : Uri.tryParse(account.url.trim());
    final ready = selection != null && selection.account.hasValidKey;
    final defaultSize = CoverDestination.defaultSizeFor(uri);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  labels.aiDefaultImageModel,
                  style: theme.textTheme.labelMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  selection == null
                      ? '请在 AI 设置中指定默认生图模型'
                      : '${selection.account.title} · ${selection.model}',
                  style: theme.textTheme.titleSmall,
                ),
                if (uri != null &&
                    uri.host.isNotEmpty &&
                    (uri.scheme == 'https' || uri.scheme == 'http'))
                  Text(uri.origin, style: style),
                if (account != null && !account.hasValidKey)
                  Text(
                    labels.settingsAiProviderNoValidKeys,
                    style: style?.copyWith(color: theme.colorScheme.error),
                  ),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: _busy ? null : _settings,
                      icon: const Icon(Icons.settings_outlined, size: 17),
                      label: Text(labels.settingsAi),
                    ),
                    if (account != null)
                      TextButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _settings(providerId: account.id),
                        icon: const Icon(Icons.key_outlined, size: 17),
                        label: Text(labels.settingsAiProviderApiKeys),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('cover-prompt'),
          controller: _prompt,
          enabled: !_busy,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          minLines: 3,
          maxLines: 6,
          decoration: const InputDecoration(
            labelText: '封面提示词',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: 10),
        if (_options.extraPrompt.isNotEmpty)
          Text(_options.extraPrompt, style: theme.textTheme.bodyMedium),
        ListTile(
          key: const ValueKey('cover-options'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.tune_rounded),
          title: const Text('生成参数'),
          subtitle: Text(_options.label(defaultSize)),
          trailing: const Icon(Icons.chevron_right),
          onTap: _busy
              ? null
              : () async {
                  final result = await showDialog<CoverOptions>(
                    context: context,
                    builder: (_) => CoverParameters(
                      initial: _options,
                      defaultSize: defaultSize,
                    ),
                  );
                  if (!mounted || _closed || result == null) return;
                  setState(() {
                    _options = result;
                    _error = null;
                  });
                },
        ),
        if (!_includesBookInfo) Text('已按隐私设置省略书名和作者。', style: style),
        Text('只发送上方提示词和生成参数，不上传原书、旧封面或笔记。每次生成一张，服务商可能收费。', style: style),
        if (account?.id == zhipuPreset.id)
          Text('将从智谱返回的链接下载图片，下载时不携带密钥。', style: style),
        const SizedBox(height: 10),
        if (_request != null) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          const Text('正在等待生成封面…', textAlign: TextAlign.center),
        ] else
          FilledButton.tonalIcon(
            onPressed: _busy || !ready ? null : () => _generate(selection),
            icon: const Icon(Icons.auto_awesome_outlined),
            label: Text(_generated == null ? '生成封面' : '重新生成'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_ai) ref.watch(aiProvidersProvider);
    final selection = _ai
        ? ref.read(aiProvidersProvider.notifier).getDefaultImageModel()
        : null;
    return PopScope(
      canPop: !_saving,
      onPopInvokedWithResult: (popped, _) {
        if (popped) _close();
      },
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('更换封面', style: theme.textTheme.titleLarge),
                      const SizedBox(height: 6),
                      Text(
                        widget.book.title,
                        style: theme.textTheme.bodyMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (EnvVar.enableAIFeature) ...[
                        const SizedBox(height: 16),
                        SegmentedButton<bool>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(
                              value: false,
                              icon: Icon(Icons.photo_outlined),
                              label: Text('本机图片'),
                            ),
                            ButtonSegment(
                              value: true,
                              icon: Icon(Icons.auto_awesome_outlined),
                              label: Text('AI 生成'),
                            ),
                          ],
                          selected: {_ai},
                          onSelectionChanged: _busy
                              ? null
                              : (values) => setState(() {
                                  _ai = values.single;
                                  _error = null;
                                }),
                        ),
                      ],
                      const SizedBox(height: 22),
                      LayoutBuilder(
                        builder: (context, box) {
                          final controls = _ai
                              ? _aiControls(selection)
                              : _localControls();
                          if (box.maxWidth >= 510) {
                            return Row(
                              children: [
                                SizedBox(width: 200, child: _art(166)),
                                const SizedBox(width: 20),
                                Expanded(child: controls),
                              ],
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _art(128),
                              const SizedBox(height: 18),
                              controls,
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              if (_error != null)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * .22,
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                    child: Text(
                      _error!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TextButton(
                      onPressed: _saving
                          ? null
                          : () {
                              _close();
                              Navigator.of(context).pop();
                            },
                      child: const Text('取消'),
                    ),
                    if (_request != null)
                      OutlinedButton(
                        onPressed: _stop,
                        child: const Text('停止生成'),
                      )
                    else
                      FilledButton(
                        onPressed: _busy || _preview == null ? null : _apply,
                        child: Text(_saving ? '正在保存…' : '使用此封面'),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
