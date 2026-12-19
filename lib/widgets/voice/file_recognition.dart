import 'dart:io';

import 'package:anx_reader/service/voice/config.dart';
import 'package:anx_reader/service/voice/doubao_file.dart';
import 'package:anx_reader/service/voice/speech.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;

Future<void> showDoubaoFileRecognition(
  BuildContext context,
  Future<String?> Function() loadApiKey, {
  ValueChanged<String>? onInsert,
  DoubaoFileMode initialMode = DoubaoFileMode.standard,
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (context) => AlertDialog(
    title: const Text('豆包录音文件识别'),
    scrollable: true,
    content: SizedBox(
      width: 440,
      child: DoubaoFilePane(
        loadApiKey: loadApiKey,
        initialMode: initialMode,
        onCancel: () => Navigator.pop(context),
        onInsert: onInsert == null
            ? null
            : (text) {
                Navigator.pop(context);
                onInsert(text);
              },
      ),
    ),
  ),
);

class DoubaoFileModePicker extends StatelessWidget {
  const DoubaoFileModePicker({
    super.key,
    required this.mode,
    required this.onChanged,
  });

  final DoubaoFileMode mode;
  final ValueChanged<DoubaoFileMode> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const Text('录音识别'),
      const SizedBox(width: 16),
      Expanded(
        child: DropdownButton<DoubaoFileMode>(
          isExpanded: true,
          value: mode,
          items: [
            for (final item in DoubaoFileMode.values)
              DropdownMenuItem(value: item, child: Text(item.label)),
          ],
          onChanged: (item) {
            if (item != null) onChanged(item);
          },
        ),
      ),
    ],
  );
}

enum _Source {
  local('本机文件'),
  link('音频链接'),
  task('查询任务');

  const _Source(this.label);
  final String label;
}

Future<File?> _pickAudio() async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: DoubaoFileSpeech.extensions,
    withData: false,
    allowMultiple: false,
  );
  if (result == null) return null;
  final name = result.files.single.path;
  if (name == null) throw const SpeechError('无法打开文件，请先下载到本机。');
  return File(name);
}

/// All state is local to this pane. Opening a file or editing a URL never
/// contacts a provider. A transcript is copied/inserted only by explicit action.
class DoubaoFilePane extends StatefulWidget {
  const DoubaoFilePane({
    super.key,
    required this.loadApiKey,
    required this.onCancel,
    this.onInsert,
    this.initialMode = DoubaoFileMode.standard,
    this.clientFactory,
    this.pickAudio = _pickAudio,
  });
  final Future<String?> Function() loadApiKey;
  final VoidCallback onCancel;
  final ValueChanged<String>? onInsert;
  final DoubaoFileMode initialMode;
  final http.Client Function()? clientFactory;
  final Future<File?> Function() pickAudio;

  @override
  State<DoubaoFilePane> createState() => _DoubaoFilePaneState();
}

class _DoubaoFilePaneState extends State<DoubaoFilePane> {
  final _link = TextEditingController();
  final _id = TextEditingController();
  final _text = TextEditingController();
  _Source _source = _Source.local;
  late DoubaoFileMode _mode = widget.initialMode;
  File? _file;
  int _bytes = 0;
  bool _picking = false,
      _authorizing = false,
      _finished = false,
      _closed = false;
  String? _error, _hint;
  DoubaoFileSpeech? _job;
  FileSpeechStatus? _status;

  void _close() {
    _closed = true;
    _job?.close();
    _job = null;
  }

  @override
  void dispose() {
    _close();
    _text.dispose();
    _id.dispose();
    _link.dispose();
    super.dispose();
  }

  Future<void> _select() async {
    if (_picking || _job != null) return;
    setState(() {
      _picking = true;
      _error = null;
      _hint = null;
    });
    try {
      final file = await widget.pickAudio();
      if (file == null || _closed) return;
      final size = await file.length();
      if (_closed) return;
      if (size <= 0 || size > DoubaoFileSpeech.maxFileBytes) {
        throw const SpeechError('请选择非空、大小不超过 100 MB 的音频。');
      }
      _file = file;
      _bytes = size;
    } catch (error) {
      _file = null;
      _error = error is SpeechError ? error.message : '无法选择文件，请检查读取权限。';
    } finally {
      if (!_closed) setState(() => _picking = false);
    }
  }

  void _pause() {
    final job = _job;
    if (job == null) return;
    job.close();
    setState(() {
      _job = null;
      _hint = job.taskId == null
          ? '已停止。已发送的音频无法撤回。'
          : '已停止本机查询，云端可能仍在处理。可用原任务 ID 继续查询。';
    });
  }

  Future<void> _start() async {
    if (_closed || _job != null || _picking || _authorizing) return;
    final input = _source;
    final link = _link.text.trim(), id = _id.text.trim();
    final file = _file;
    final error = switch (input) {
      _Source.link => DoubaoFileSpeech.linkError(link),
      _Source.local => file == null ? '请先选择音频文件。' : null,
      _Source.task => DoubaoFileSpeech.validId(id) ? null : '请输入有效的标准版任务 ID。',
    };
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _authorizing = true;
      _error = null;
      _hint = null;
      _status = null;
    });
    final String? key;
    try {
      key = await widget.loadApiKey();
      if (_closed) return;
      if (key == null) {
        _error = '请先在语音设置中填写并保存豆包 API Key。';
        return;
      }
    } catch (_) {
      _error = '无法读取豆包语音密钥，请检查本机安全存储。';
      return;
    } finally {
      if (!_closed) setState(() => _authorizing = false);
    }
    late final DoubaoFileSpeech job;
    job = DoubaoFileSpeech(
      key,
      mode: _mode,
      client: widget.clientFactory?.call(),
      onStatus: (status) {
        if (_closed || _job != job) return;
        setState(() {
          _status = status;
          if (job.taskId case final task?) {
            _source = _Source.task;
            _id.text = task;
          }
        });
      },
    );
    setState(() => _job = job);
    try {
      final result = await switch (input) {
        _Source.link => job.recognizeLink(link),
        _Source.local => job.recognizeFile(file!),
        _Source.task => job.query(id),
      };
      if (_closed || _job != job) return;
      _text.text = result;
      _finished = true;
      _link.clear();
      _file = null;
    } catch (error) {
      if (_closed || _job != job) return;
      if (job.taskId == null) {
        _source = input;
        _id.clear();
      }
      _error = error is SpeechError ? error.message : '识别未完成，请稍后重试。';
    } finally {
      job.close();
      if (!_closed && _job == job) setState(() => _job = null);
    }
  }

  Future<void> _copy(String value, String label) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (!_closed) setState(() => _hint = '已复制$label');
    } catch (_) {
      if (!_closed) setState(() => _error = '无法复制，请手动选择文字。');
    }
  }

  Widget _field(TextEditingController controller, String label, String hint) =>
      TextField(
        key: ValueKey(label),
        controller: controller,
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        smartQuotesType: SmartQuotesType.disabled,
        smartDashesType: SmartDashesType.disabled,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          floatingLabelBehavior: FloatingLabelBehavior.always,
          border: const OutlineInputBorder(),
          suffixIcon: controller == _id
              ? IconButton(
                  tooltip: '复制任务 ID',
                  icon: const Icon(Icons.copy_outlined),
                  onPressed: () {
                    if (_id.text.isNotEmpty) _copy(_id.text, '任务 ID');
                  },
                )
              : null,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall;
    final busy = _job != null;
    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _close();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_finished) ...[
            Text('识别完成', style: theme.textTheme.titleMedium),
            const SizedBox(height: 10),
            TextField(
              controller: _text,
              minLines: 3,
              maxLines: 7,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              decoration: const InputDecoration(
                labelText: '识别文字',
                border: OutlineInputBorder(),
              ),
            ),
            if (widget.onInsert != null) Text('可编辑后插入草稿，不会自动提问。', style: small),
          ] else if (_authorizing) ...[
            const Text('正在读取本机保存的豆包密钥…'),
          ] else if (busy) ...[
            Text(_status?.label ?? '正在准备…', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
            const SizedBox(height: 12),
            if (_job!.taskId case final task?) ...[
              Row(
                children: [
                  Expanded(child: SelectableText('任务 ID\n$task', style: small)),
                  IconButton(
                    tooltip: '复制任务 ID',
                    onPressed: () => _copy(task, '任务 ID'),
                    icon: const Icon(Icons.copy_outlined),
                  ),
                ],
              ),
              Text('关闭后停止本机查询。长录音可先复制任务 ID，稍后在「查询任务」中继续。', style: small),
            ] else
              Text('停止后，已发送的音频无法撤回。', style: small),
          ] else ...[
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final source in _Source.values)
                  ChoiceChip(
                    label: Text(source.label),
                    selected: source == _source,
                    showCheckmark: false,
                    onSelected: _picking
                        ? null
                        : (_) => setState(() {
                            _source = source;
                            _error = null;
                            _hint = null;
                          }),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (_source == _Source.link) ...[
              _field(_link, '音频直链', 'https://…/audio.mp3'),
              const SizedBox(height: 8),
              Text(
                '豆包标准版 2.0 · MP3、WAV、OGG，最多 512 MB / 5 小时。'
                '将发送完整链接（含访问参数），由豆包下载音频。请确保链接有效且可直接访问。',
                style: small,
              ),
            ] else if (_source == _Source.local) ...[
              DoubaoFileModePicker(
                mode: _mode,
                onChanged: (mode) => setState(() {
                  _mode = mode;
                  _error = null;
                  _hint = null;
                }),
              ),
              OutlinedButton.icon(
                onPressed: _picking ? null : _select,
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(_file == null ? '选择音频文件' : '重新选择'),
              ),
              if (_file case final file?)
                Text(
                  '${path.basename(file.path)} · ${(_bytes / 1024 / 1024).toStringAsFixed(2)} MB',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              const SizedBox(height: 8),
              Text(
                '支持 MP3、WAV、OGG（Opus），文件大小不超过 100 MB。'
                '确认后将音频直接发送给豆包。'
                '${_mode == DoubaoFileMode.standard ? '提交后自动查询结果，无需音频链接。' : '极速版需单独开通，音频最长 2 小时。'}',
                style: small,
              ),
            ] else ...[
              _field(_id, '任务 ID', '粘贴标准版任务 ID'),
              const SizedBox(height: 8),
              Text('仅查询原任务，不会重新提交音频。', style: small),
            ],
            if (_source != _Source.task)
              Text('云端识别可能计费。不会上传书籍、选文或提问草稿。', style: small),
          ],
          if (_error != null)
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          if (_hint != null) Text(_hint!, style: small),
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton(
                onPressed: () {
                  _close();
                  widget.onCancel();
                },
                child: Text(_finished || busy ? '关闭' : '取消'),
              ),
              if (busy)
                OutlinedButton(
                  onPressed: _pause,
                  child: Text(
                    _status == FileSpeechStatus.uploading ? '停止发送' : '停止查询',
                  ),
                )
              else if (_finished) ...[
                TextButton(
                  onPressed: () => _copy(_text.text, '识别文字'),
                  child: const Text('复制全文'),
                ),
                if (widget.onInsert case final insert?)
                  FilledButton(
                    onPressed: () {
                      final text = _text.text.trim();
                      if (text.isEmpty || _closed) return;
                      _close();
                      insert(text);
                    },
                    child: const Text('插入草稿'),
                  )
                else
                  FilledButton(
                    onPressed: () => setState(() {
                      _finished = false;
                      _text.clear();
                      _id.clear();
                      _source = _Source.local;
                      _hint = null;
                      _error = null;
                    }),
                    child: const Text('继续识别'),
                  ),
              ] else if (!_authorizing) ...[
                FilledButton(
                  onPressed:
                      _picking || _source == _Source.local && _file == null
                      ? null
                      : _start,
                  child: Text(_source == _Source.task ? '查询结果' : '发送给豆包识别'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
