import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/cover_generation.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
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
  late final _prompt = TextEditingController(
    text: coverPrompt(widget.book.title, widget.book.author),
  );
  final _key = TextEditingController(), _custom = TextEditingController();
  final _scroll = ScrollController();
  bool _ai = false, _picking = false, _saving = false, _closed = false;
  PreparedCover? _local, _generated;
  PreparedCover? get _preview => _ai ? _generated : _local;
  String? _error;
  CoverGeneration? _request;
  bool _lookingUp = false;
  List<String>? _detected;
  bool get _busy => _picking || _saving || _request != null;
  List<CoverDestination> _services = [];
  late CoverDestination _service;
  String _model = '';

  void _select(CoverDestination service) {
    _key.clear();
    _custom.clear();
    _service = service;
    _detected = null;
    _model = service.models.first;
    _error = null;
  }

  void _servicesFromSettings() {
    _services = CoverDestination.choices(
      ref.read(aiProvidersProvider),
      Prefs().selectedAiService,
    );
    _select(_services.first);
  }

  Future<void> _manage() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const AiProviderListPage()));
    if (mounted && !_closed) setState(_servicesFromSettings);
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
    _key.dispose();
    _custom.dispose();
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
      _error = _lookingUp ? null : '已停止等待。已发出的请求可能仍会计费。';
    });
  }

  void _revealPreview() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _generate({bool lookup = false}) async {
    if (_busy || _closed) return;
    final source = _service.account;
    bool sameAccount() =>
        source == null ||
        ModelGateway.resolve(
              providers: ref.read(aiProvidersProvider),
              id: source.id,
            ) ==
            source;
    if (!sameAccount()) {
      setState(() {
        _servicesFromSettings();
        _error = '服务配置已更新，请核对接收方和模型后再生成。';
      });
      return;
    }
    FocusScope.of(context).unfocus();
    final request = CoverGeneration(
      _service,
      transport: widget.clientFactory?.call(),
    );
    setState(() {
      _request = request;
      _lookingUp = lookup;
      _error = null;
    });
    bool active() => !_closed && _request == request && sameAccount();
    try {
      if (lookup) {
        final ids = await request.availableModels(
          temporaryKey: _key.text,
          active: active,
        );
        if (!active()) return;
        _detected = ids;
        _model = ids.first;
        return;
      }
      final image = await request.generate(
        prompt: _prompt.text,
        model: _model.isEmpty ? _custom.text : _model,
        temporaryKey: _key.text,
        active: active,
      );
      if (!active()) return;
      _generated = image;
      _revealPreview();
      if (source != null) {
        final notifier = ref.read(aiProvidersProvider.notifier);
        notifier.advanceKeyIndex(source.id, sent: source);
        // Keep the explicit destination, even if the default chat provider changed.
        final updated = CoverDestination.choices(
          ref.read(aiProvidersProvider),
          source.id,
        );
        final next = updated
            .where((d) => d.account?.id == source.id)
            .firstOrNull;
        if (next != null) {
          _services = updated;
          _service = next;
        }
      }
    } catch (error) {
      if (!_closed && _request == request) {
        _error = error is CoverError ? error.message : '生成封面失败，请检查生图服务。';
      }
    } finally {
      request.close();
      if (!_closed && _request == request) setState(() => _request = null);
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
    final cover = _preview;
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
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 10),
        Text(
          cover == null ? '当前封面' : '新封面预览',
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

  Widget _aiControls() {
    final style = Theme.of(context).textTheme.bodySmall;
    final hasAccount = _service.account != null;
    final models = _detected ?? _service.models;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<CoverDestination>(
                key: ObjectKey(_service),
                initialValue: _service,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: '生图服务',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (final s in _services)
                    DropdownMenuItem(
                      value: s,
                      child: Text(s.title, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (s) {
                        if (s != null) setState(() => _select(s));
                      },
              ),
            ),
            IconButton(
              tooltip: '管理 AI 服务',
              onPressed: _busy ? null : _manage,
              icon: const Icon(Icons.settings_outlined),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                key: ValueKey((_service, _model)),
                initialValue: _model,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: '生图模型',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (final id in models)
                    DropdownMenuItem(
                      value: id,
                      child: Text(id, overflow: TextOverflow.ellipsis),
                    ),
                  const DropdownMenuItem(
                    value: '',
                    child: Text('自定义模型或接入点 ID'),
                  ),
                ],
                onChanged: _busy
                    ? null
                    : (v) {
                        if (v != null) {
                          setState(() {
                            _model = v;
                            _error = null;
                          });
                        }
                      },
              ),
            ),
            TextButton(
              onPressed: _busy ? null : () => _generate(lookup: true),
              child: const Text('自动选择'),
            ),
          ],
        ),
        if (_detected != null)
          Text('从账号可见的模型中找到 ${models.length} 个生图模型。', style: style),
        if (_model.isEmpty) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _custom,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: '模型或接入点 ID',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ],
        if (!hasAccount) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _key,
            onChanged: (_) {
              if (_detected != null) {
                setState(() {
                  _detected = null;
                  _model = _service.models.first;
                });
              }
            },
            enabled: !_busy,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            decoration: InputDecoration(
              labelText: _service.seedream ? '火山方舟 API Key' : 'OpenAI API Key',
              hintText: '仅在此窗口中使用',
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ],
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
        Text(
          '${hasAccount ? '使用已配置的密钥' : '临时密钥不保存'} · ${_service.endpoint.origin}',
          style: style,
        ),
        const SizedBox(height: 4),
        Text('仅发送上方提示词，不上传原书、旧封面或笔记。每次生成一张，服务商可能收费。', style: style),
        const SizedBox(height: 10),
        if (_request != null) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(
            _lookingUp ? '正在查询生图模型…' : '正在等待生成封面…',
            textAlign: TextAlign.center,
          ),
        ] else
          FilledButton.tonalIcon(
            onPressed: _busy ? null : _generate,
            icon: const Icon(Icons.auto_awesome_outlined),
            label: Text(_generated == null ? '生成封面' : '重新生成'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
                                  if (_ai && _services.isEmpty) {
                                    _servicesFromSettings();
                                  }
                                }),
                        ),
                      ],
                      const SizedBox(height: 22),
                      LayoutBuilder(
                        builder: (context, box) {
                          final controls = _ai
                              ? _aiControls()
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                  child: Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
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
                        child: Text(_lookingUp ? '停止查询' : '停止生成'),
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
