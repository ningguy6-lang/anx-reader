import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader/service/convert_to_epub/pdf/config.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:flutter/material.dart';

Future<ConversionConfig?> openConversionSettings(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push<ConversionConfig>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('PDF 转 EPUB')),
          body: const ConversionSettings(returnOnSave: true),
        ),
      ),
    );

class ConversionSettings extends StatefulWidget {
  const ConversionSettings({
    super.key,
    this.returnOnSave = false,
    this.store = ConversionConfig.device,
  });
  final bool returnOnSave;
  final DeviceStore store;

  @override
  State<ConversionSettings> createState() => _ConversionSettingsState();
}

class _ConversionSettingsState extends State<ConversionSettings> {
  final _address = TextEditingController();
  final _key = TextEditingController();
  ConversionOverview? _saved;
  bool _needsAccess = false;
  bool _keepKey = false;
  var _service = ConversionService.marker;
  bool _busy = true;
  bool _failed = false;
  bool _restore = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _address.dispose();
    _key.dispose();
    super.dispose();
  }

  void _select(ConversionService service) {
    _service = service;
    _address.text = _saved?.service == service
        ? _saved!.endpoint.toString()
        : switch (service) {
            ConversionService.datalab => ConversionConfig.cloudUrl,
            ConversionService.marker => ConversionConfig.localUrl,
            ConversionService.epub => '',
          };
    _key.clear();
    _keepKey = _saved?.service == service && _saved!.hasKey;
    _message = null;
    _restore = false;
  }

  Future<void> _load({bool edit = false}) async {
    setState(() => _busy = true);
    try {
      final view = await ConversionConfig.settings(widget.store, edit: edit);
      if (!mounted) return;
      _needsAccess = view.needsAccess;
      _saved = view.saved;
      _select(_saved?.service ?? ConversionService.marker);
      _failed = false;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save({bool clear = false}) async {
    if (_busy || _needsAccess) return;
    setState(() => _busy = true);
    try {
      final current = clear ? null : await ConversionConfig.load(widget.store);
      if (!mounted) return;
      if (!clear && current?.overview != _saved) {
        _saved = current?.overview;
        _select(current?.service ?? ConversionService.marker);
        _message = '配置已变动，请检查后再保存。';
        return;
      }
      final retain =
          _keepKey &&
          _key.text.trim().isEmpty &&
          current?.service == _service &&
          current?.endpoint.toString() == _address.text;
      final config = clear
          ? null
          : ConversionConfig(
              service: _service,
              address: _address.text,
              apiKey: retain ? current!.key : _key.text,
              previous: current,
              restoreWarning: _restore,
            );
      if (config == null) {
        await ConversionConfig.clear(widget.store);
      } else {
        await config.save(widget.store);
      }
      if (!mounted) return;
      _saved = config?.overview;
      _select(config?.service ?? ConversionService.marker);
      _message = clear ? '已清除本机转换设置。' : '已在本机保存。';
      if (widget.returnOnSave) Navigator.of(context).pop(config);
    } on ConversionFailure catch (e) {
      _message = e.message;
    } catch (_) {
      _message = '无法保存设置，请解锁系统安全存储后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_busy) return const Center(child: CircularProgressIndicator());
    if ((_needsAccess || _failed) && SystemDeviceStore.locked) {
      return const Center(child: Text(SystemDeviceStore.lockedMessage));
    }
    if (_failed || _needsAccess) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!_failed) const Text('查看或配置 PDF 转换服务时，macOS 可能会请求钥匙串授权。'),
            SettingFocus.mark(
              context,
              SettingFocus.of(context),
              TextButton(
                onPressed: () => _load(edit: true),
                child: Text(_failed ? '无法读取转换设置，解锁系统安全存储后重试' : '读取并编辑转换设置'),
              ),
            ),
          ],
        ),
      );
    }
    final cloud = _service == ConversionService.datalab;
    final skip =
        _saved?.ask == false &&
        _saved?.service == _service &&
        _saved?.endpoint.toString() == _address.text &&
        _key.text.isEmpty &&
        (_saved?.hasKey != true || _keepKey);
    return SafeArea(
      child: settingsList(
        context,
        padding: const EdgeInsets.all(20),
        children: [
          Text('PDF 转 EPUB', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          const Text(
            '在书架右键或长按 PDF，选择「更多 → 转换为 EPUB」。转换服务会收到完整 PDF，生成的重排版单独加入书架。原书、笔记和阅读进度保留。',
          ),
          const SizedBox(height: 22),
          SettingFocus.mark(
            context,
            '转换服务',
            DropdownButtonFormField<ConversionService>(
              initialValue: _service,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: '转换服务',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final value in ConversionService.values)
                  DropdownMenuItem(value: value, child: Text(value.label)),
              ],
              onChanged: (value) {
                if (value != null && value != _service) {
                  setState(() => _select(value));
                }
              },
            ),
          ),
          const SizedBox(height: 12),
          Text(switch (_service) {
            ConversionService.marker => '需要已运行的 Marker 服务。填写 /marker/upload 完整地址，或只填主机和端口。返回的 HTML 和图片会在本机生成 EPUB。',
            ConversionService.datalab =>
              '使用 Datalab 的云端识别和排版服务，可能按页收费。需要独立的 Datalab API Key。',
            ConversionService.epub => '填写接收 multipart/form-data 的 POST 地址。文件字段为 file，output_format 为 epub，接口应直接返回 EPUB 文件。',
          }),
          const SizedBox(height: 16),
          SettingFocus.mark(
            context,
            '接口地址',
            TextField(
              controller: _address,
              readOnly: cloud,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: '接口地址',
                border: OutlineInputBorder(),
                hintText: 'https://…',
              ),
              onChanged: (_) => setState(() {
                _key.clear();
                _keepKey = false;
                _message = null;
              }),
            ),
          ),
          const SizedBox(height: 16),
          SettingFocus.mark(
            context,
            '转换 API Key',
            TextField(
              controller: _key,
              obscureText: true,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: cloud ? 'Datalab API Key' : 'API Key（可选，Bearer）',
                hintText: _keepKey ? '已保存，留空保持原密钥' : null,
                floatingLabelBehavior: FloatingLabelBehavior.always,
                suffixIcon: _keepKey && !cloud && _key.text.isEmpty
                    ? IconButton(
                        tooltip: '保存时移除密钥',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => setState(() => _keepKey = false),
                      )
                    : null,
                border: const OutlineInputBorder(),
                helperText: '仅保存在本机安全存储中。更换地址后需重新填写。',
                helperMaxLines: 2,
              ),
              onChanged: (_) => setState(() => _message = null),
            ),
          ),
          const SizedBox(height: 12),
          if (skip)
            SettingFocus.mark(
              context,
              '上传前再次提醒',
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('上传前再次提醒'),
                subtitle: const Text('开启并保存后，下次转换会重新询问。'),
                value: _restore,
                onChanged: (value) => setState(() => _restore = value),
              ),
            )
          else
            SettingFocus.mark(
              context,
              '上传前再次提醒',
              const Text('上传前会确认接收方。可在确认弹窗中永久关闭当前接口的提醒，换配置后自动恢复。'),
            ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _save,
            child: Text(widget.returnOnSave ? '保存并继续' : '保存设置'),
          ),
          if (_saved != null && !widget.returnOnSave)
            TextButton(
              onPressed: () => _save(clear: true),
              child: const Text('清除本机转换设置和密钥'),
            ),
          if (_message != null) Text(_message!, textAlign: TextAlign.center),
        ],
      ),
    );
  }
}
