import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_endpoint.dart';
import 'package:anx_reader/service/ai/ai_model_service.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/prompt_generate.dart';
import 'package:anx_reader/widgets/ai/ai_stream.dart';
import 'package:anx_reader/widgets/common/anx_button.dart';
import 'package:anx_reader/widgets/common/anx_segmented_button.dart';
import 'package:anx_reader/widgets/common/container/filled_container.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:uuid/uuid.dart';

String customAiProviderTitle(L10n l10n, AiProtocol protocol) =>
    '${l10n.settingsAiProviderCustom} ${protocol == AiProtocol.claude ? 'Claude' : 'OpenAI'}';

class AiProviderDetailPage extends ConsumerStatefulWidget {
  final String? providerId; // null for new provider
  final AiProtocol? template;

  const AiProviderDetailPage({
    super.key,
    required this.providerId,
    this.template,
  });

  @override
  ConsumerState<AiProviderDetailPage> createState() =>
      _AiProviderDetailPageState();
}

class _AiProviderDetailPageState extends ConsumerState<AiProviderDetailPage> {
  late TextEditingController _nameController;
  late TextEditingController _urlController;
  late TextEditingController _modelController;
  final _keyController = TextEditingController();
  final _draftId = '$customAiPrefix${const Uuid().v4()}';
  AiProvider? _original;
  bool _exact = false;
  bool _obscure = true;
  bool _saving = false;
  bool _setDefault = false;
  bool _named = false;
  bool get _custom => widget.providerId == null
      ? _selectedProtocol != AiProtocol.gemini
      : isCustomAiProfile(widget.providerId!);
  bool get _fixedProtocol =>
      widget.template != null || (_custom && widget.providerId != null);

  AiProtocol _selectedProtocol = AiProtocol.openai;
  AiReasoningEffort _reasoningEffort = AiReasoningEffort.auto;
  List<AiApiKey> _apiKeys = [];
  bool _isModified = false;
  bool _isFetchingModels = false;

  @override
  void initState() {
    super.initState();

    final provider = widget.providerId != null
        ? ref
              .read(aiProvidersProvider)
              .firstWhere((p) => p.id == widget.providerId)
        : null;

    _nameController = TextEditingController(text: provider?.title ?? '');
    _urlController = TextEditingController(text: provider?.url ?? '');
    _modelController = TextEditingController(text: provider?.model ?? '');
    _original = provider;
    _selectedProtocol =
        provider?.protocol ?? widget.template ?? AiProtocol.openai;
    // Preserve arbitrary paths, while standard endpoints remain editable as bases.
    _exact =
        provider != null &&
        _custom &&
        _preview()?.request.toString() != provider.url;
    _reasoningEffort = provider?.reasoningEffort ?? AiReasoningEffort.auto;
    _apiKeys = provider?.apiKeys.toList() ?? [];

    _nameController.addListener(() => setState(() => _isModified = true));
    _urlController.addListener(() => setState(() => _isModified = true));
    _modelController.addListener(() => setState(() => _isModified = true));
    _keyController.addListener(() => setState(() => _isModified = true));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_named || widget.template == null || _original != null) return;
    _named = true;
    final title = customAiProviderTitle(L10n.of(context), _selectedProtocol);
    final names = ref.read(aiProvidersProvider).map((p) => p.title).toSet();
    var name = title;
    for (var i = 2; names.contains(name); i++) {
      name = '$title $i';
    }
    _nameController.text = name;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    _modelController.dispose();
    _keyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final provider = _original;
    final endpoint = _preview();
    final searchApi = SearchApi.identify(
      endpoint?.request.toString() ?? _urlController.text,
      _selectedProtocol,
    );
    final suffix = _selectedProtocol == AiProtocol.claude
        ? '/messages'
        : '/chat/completions';
    final canReuseKey = _canReuseKey(endpoint);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _fixedProtocol
              ? customAiProviderTitle(l10n, _selectedProtocol)
              : widget.providerId == null
              ? l10n.settingsAiProvidersAdd
              : l10n.settingsAiProviderName,
        ),
        actions: [
          if (_isModified || _custom)
            TextButton(
              onPressed: _saving ? null : _saveProvider,
              child: Text(l10n.commonSave),
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Provider Name
            TextField(
              controller: _nameController,
              decoration: InputDecoration(
                labelText: l10n.settingsAiProviderName,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),

            if (!_fixedProtocol) ...[
              Text(
                l10n.settingsAiProviderProtocol,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              AnxSegmentedButton<AiProtocol>(
                selected: {_selectedProtocol},
                segments: [
                  SegmentButtonItem(
                    value: AiProtocol.openai,
                    label: l10n.settingsAiProviderProtocolOpenai,
                  ),
                  SegmentButtonItem(
                    value: AiProtocol.claude,
                    label: l10n.settingsAiProviderProtocolClaude,
                  ),
                  SegmentButtonItem(
                    value: AiProtocol.gemini,
                    label: l10n.settingsAiProviderProtocolGemini,
                  ),
                ],
                onSelectionChanged: (Set<AiProtocol> selection) {
                  setState(() {
                    _selectedProtocol = selection.first;
                    _keyController.clear();
                    _exact = false;
                    _isModified = true;
                  });
                },
              ),
              const SizedBox(height: 16),
            ],

            // API URL
            TextField(
              controller: _urlController,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: l10n.settingsAiProviderUrl,
                border: const OutlineInputBorder(),
                hintText: _custom
                    ? 'https://api.example.com/v1${_exact ? suffix : ''}'
                    : null,
                helperText: _custom
                    ? endpoint?.request.toString() ??
                          (_selectedProtocol == AiProtocol.claude
                              ? 'Claude Messages · /v1/messages'
                              : 'OpenAI Chat Completions · /v1/chat/completions')
                    : _selectedProtocol == AiProtocol.openai
                    ? l10n.settingsAiProviderUrlHint
                    : null,
                helperMaxLines: 3,
              ),
            ),
            if (_custom) ...[
              if (endpoint?.request.scheme == 'http')
                Text(
                  'HTTP 会明文传输密钥和请求内容，远程服务请使用 HTTPS。',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: Theme.of(context).colorScheme.error),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('使用完整请求地址'),
                subtitle: Text(
                  _exact ? '按填写的地址发送，不追加路径' : '可填基础地址或标准接口地址，自动补全路径',
                ),
                value: _exact,
                onChanged: (v) => setState(() => _exact = v),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _keyController,
                autocorrect: false,
                enableSuggestions: false,
                obscureText: _obscure,
                decoration: InputDecoration(
                  labelText: 'API Key',
                  border: const OutlineInputBorder(),
                  hintText: canReuseKey ? '已保存，留空沿用' : '粘贴 API Key',
                  helperText: canReuseKey
                      ? '已保存在本机，留空沿用原密钥'
                      : provider?.hasValidKey == true
                      ? '请求地址已更改，请重新填写密钥'
                      : '密钥只保存在本机的系统安全存储中',
                  helperMaxLines: 2,
                  suffixIcon: IconButton(
                    tooltip: _obscure ? '显示输入的密钥' : '隐藏密钥',
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),

            // Model
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _modelController,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: l10n.settingsAiProviderModel,
                      hintText: _custom ? '手动填写模型 ID' : null,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                if (_selectedProtocol != AiProtocol.gemini) ...[
                  const SizedBox(width: 8),
                  AnxButton(
                    onPressed: _isFetchingModels ? null : _fetchModels,
                    isLoading: _isFetchingModels,
                    child: Text(l10n.settingsAiProviderFetchModels),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 24),

            if (searchApi != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.public),
                title: Text(l10n.aiWebSearch),
                subtitle: searchApi.supports(_modelController.text.trim())
                    ? Text(l10n.aiWebHint)
                    : searchApi.suggestion != null
                    ? Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: () =>
                              _modelController.text = searchApi.suggestion!,
                          child: Text(
                            '${l10n.aiWebSwitch} → ${searchApi.suggestion}',
                          ),
                        ),
                      )
                    : Text(l10n.aiWebHint),
              ),
            if (_selectedProtocol == AiProtocol.openai)
              _buildAdvancedSettingsCard(context),
            if (_custom &&
                provider?.enabled != false &&
                (provider == null ||
                    ref
                            .read(aiProvidersProvider.notifier)
                            .getSelectedProvider()
                            ?.id !=
                        provider.id))
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.settingsAiProviderSetDefault),
                value: _setDefault,
                onChanged: (v) => setState(() => _setDefault = v),
              ),
            const SizedBox(height: 16),

            if (!_custom) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    l10n.settingsAiProviderApiKeys,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  IconButton(
                    icon: const Icon(Icons.add),
                    onPressed: _addApiKey,
                    tooltip: l10n.settingsAiProviderAddKey,
                  ),
                ],
              ),
              const SizedBox(height: 8),

              if (_apiKeys.isEmpty)
                FilledContainer(
                  margin: const EdgeInsets.symmetric(vertical: 8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 16,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Icon(
                          Icons.key_off_outlined,
                          color: Theme.of(context).colorScheme.onSurface
                              .withAlpha(120),
                        ),
                        Text(
                          l10n.settingsAiProviderNoValidKeys,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(context).colorScheme.onSurface
                                    .withAlpha(150),
                              ),
                          textAlign: TextAlign.center,
                        ),
                        AnxButton.icon(
                          onPressed: _addApiKey,
                          icon: const Icon(Icons.add),
                          label: Text(l10n.settingsAiProviderAddKey),
                        ),
                      ],
                    ),
                  ),
                )
              else
                ..._apiKeys.asMap().entries.map((entry) {
                  final index = entry.key;
                  final apiKey = entry.value;
                  return _buildApiKeyTile(apiKey, index);
                }),

              const SizedBox(height: 24),
            ],

            // Test Connection Button (at bottom)
            if (provider != null || _custom)
              SizedBox(
                width: double.infinity,
                child: AnxButton.outlined(
                  onPressed: _testConnection,
                  child: Text(l10n.settingsAiProviderTestConnection),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildAdvancedSettingsCard(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final accent = colorScheme.secondary;
    return FilledContainer(
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        childrenPadding: const EdgeInsets.all(16),
        shape: const Border(),
        collapsedShape: const Border(),
        iconColor: accent,
        collapsedIconColor: accent.withValues(alpha: 0.82),
        title: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Icons.tune_rounded, size: 18, color: accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.settingsAdvanced,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        children: [
          DropdownButtonFormField<AiReasoningEffort>(
            initialValue: _reasoningEffort,
            decoration: InputDecoration(
              labelText: l10n.settingsAiProviderReasoningEffort,
              border: const OutlineInputBorder(),
            ),
            items: [
              DropdownMenuItem(
                value: AiReasoningEffort.auto,
                child: Text(l10n.settingsAiProviderReasoningEffortAuto),
              ),
              DropdownMenuItem(
                value: AiReasoningEffort.low,
                child: Text(l10n.settingsAiProviderReasoningEffortLow),
              ),
              DropdownMenuItem(
                value: AiReasoningEffort.medium,
                child: Text(l10n.settingsAiProviderReasoningEffortMedium),
              ),
              DropdownMenuItem(
                value: AiReasoningEffort.high,
                child: Text(l10n.settingsAiProviderReasoningEffortHigh),
              ),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() {
                _reasoningEffort = value;
                _isModified = true;
              });
            },
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.settingsAiProviderReasoningEffortHelp,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildApiKeyTile(AiApiKey apiKey, int index) {
    final l10n = L10n.of(context);
    bool obscureKey = true;

    return FilledContainer(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    apiKey.label?.isNotEmpty == true
                        ? apiKey.label!
                        : 'API Key ${index + 1}',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                Switch(
                  value: apiKey.enabled,
                  onChanged: (value) {
                    setState(() {
                      _apiKeys[index] = AiApiKey(
                        id: apiKey.id,
                        key: apiKey.key,
                        enabled: value,
                        label: apiKey.label,
                        createdAt: apiKey.createdAt,
                      );
                      _isModified = true;
                    });
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _deleteApiKey(index),
                  tooltip: l10n.commonDelete,
                ),
              ],
            ),
            const SizedBox(height: 8),
            StatefulBuilder(
              builder: (context, setModalState) {
                return TextFormField(
                  initialValue: apiKey.key,
                  obscureText: obscureKey,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      icon: Icon(
                        obscureKey ? Icons.visibility_off : Icons.visibility,
                      ),
                      onPressed: () {
                        setModalState(() => obscureKey = !obscureKey);
                      },
                    ),
                  ),
                  onChanged: (value) {
                    _apiKeys[index] = AiApiKey(
                      id: apiKey.id,
                      key: value,
                      enabled: apiKey.enabled,
                      label: apiKey.label,
                      createdAt: apiKey.createdAt,
                    );
                    if (!_isModified) setState(() => _isModified = true);
                  },
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  void _addApiKey() {
    final l10n = L10n.of(context);
    final labelController = TextEditingController();
    final keyController = TextEditingController();

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.settingsAiProviderAddKey),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: labelController,
              decoration: InputDecoration(
                labelText: l10n.settingsAiProviderKeyLabel,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: keyController,
              decoration: const InputDecoration(
                labelText: 'API Key',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.commonCancel),
          ),
          TextButton(
            onPressed: () {
              if (keyController.text.isNotEmpty) {
                setState(() {
                  _apiKeys.add(
                    AiApiKey(
                      id: const Uuid().v4(),
                      key: keyController.text,
                      enabled: true,
                      label: labelController.text.isNotEmpty
                          ? labelController.text
                          : null,
                      createdAt: DateTime.now(),
                    ),
                  );
                  _isModified = true;
                });
                Navigator.pop(context);
              }
            },
            child: Text(l10n.commonConfirm),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteApiKey(int index) async {
    final l10n = L10n.of(context);
    bool confirmed = false;

    await SmartDialog.show(
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.commonConfirm),
        content: Text(l10n.commonDelete),
        actions: [
          TextButton(
            onPressed: () {
              confirmed = false;
              SmartDialog.dismiss();
            },
            child: Text(l10n.commonCancel),
          ),
          TextButton(
            onPressed: () {
              confirmed = true;
              SmartDialog.dismiss();
            },
            child: Text(l10n.commonConfirm),
          ),
        ],
      ),
    );

    if (confirmed) {
      setState(() {
        _apiKeys.removeAt(index);
        _isModified = true;
      });
    }
  }

  AiEndpoint? _preview() {
    if (!_custom || _urlController.text.isEmpty) return null;
    try {
      return AiEndpoint.parse(
        _urlController.text,
        _selectedProtocol,
        exact: _exact,
      );
    } on FormatException {
      return null;
    }
  }

  bool _canReuseKey(AiEndpoint? endpoint) =>
      _original?.hasValidKey == true &&
      _original?.protocol == _selectedProtocol &&
      endpoint?.request.toString() == _original?.url;

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// Derive the recipient exactly once for model discovery, testing or saving.
  /// Testing must not change the selected provider or persist a draft.
  AiProvider? _draft({bool discover = false, bool save = false}) {
    final l10n = L10n.of(context);
    final title = _nameController.text.trim();
    if (save && title.isEmpty) {
      _message('请填写供应商名称');
      return null;
    }
    var url = _urlController.text.trim();
    var keys = _apiKeys;
    if (_custom) {
      final AiEndpoint endpoint;
      try {
        endpoint = AiEndpoint.parse(url, _selectedProtocol, exact: _exact);
      } on FormatException catch (e) {
        _message(e.message);
        return null;
      }
      url = endpoint.request.toString();
      final key = _keyController.text.trim();
      if (key.isEmpty && !_canReuseKey(endpoint)) {
        _message(
          _original?.hasValidKey == true
              ? '请求地址已更改，请为新地址重新填写 API Key'
              : l10n.settingsAiProviderNoValidKeys,
        );
        return null;
      }
      if (key.isNotEmpty) {
        if (key == 'YOUR_API_KEY' || RegExp(r'[\r\n]').hasMatch(key)) {
          _message(l10n.settingsAiProviderNoValidKeys);
          return null;
        }
        keys = [
          AiApiKey(id: const Uuid().v4(), key: key, createdAt: DateTime.now()),
        ];
      }
    }
    if (url.isEmpty) {
      _message('请填写 API 地址');
      return null;
    }
    final model = _modelController.text.trim();
    if ((!save || _custom) && !discover && model.isEmpty) {
      _message('请填写模型 ID 或从列表中选择模型');
      return null;
    }
    final base =
        _original ??
        AiProvider(
          id: _draftId,
          title: title,
          protocol: _selectedProtocol,
          url: url,
        );
    final provider = base.copyWith(
      title: title,
      url: url,
      protocol: _selectedProtocol,
      enabled: !save || base.enabled,
      apiKeys: List.unmodifiable(keys),
      model: model,
      reasoningEffort: _reasoningEffort,
      keyIndex: 0,
    );
    if (!save && !provider.hasValidKey) {
      _message(l10n.settingsAiProviderNoValidKeys);
      return null;
    }
    return provider;
  }

  Future<void> _fetchModels() async {
    final l10n = L10n.of(context);
    final draft = _draft(discover: true);
    if (draft == null) return;
    final input = (
      _urlController.text,
      _keyController.text,
      _selectedProtocol,
      _exact,
      _modelController.text,
    );
    setState(() => _isFetchingModels = true);
    final List<String> models;
    try {
      models = await fetchAiModels(
        url: draft.url,
        apiKey: draft.currentApiKey!,
        protocol: draft.protocol,
        exact: _custom,
      );
    } catch (e) {
      if (mounted) {
        _message(l10n.settingsAiProviderFetchModelsFailed(e.toString()));
      }
      return;
    } finally {
      if (mounted) setState(() => _isFetchingModels = false);
    }
    if (!mounted ||
        _saving ||
        ModalRoute.of(context)?.isCurrent != true ||
        input !=
            (
              _urlController.text,
              _keyController.text,
              _selectedProtocol,
              _exact,
              _modelController.text,
            )) {
      return;
    }
    if (models.isEmpty) {
      _message(l10n.settingsAiProviderNoModelsFound);
      return;
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.settingsAiProviderSelectModel),
        content: SizedBox(
          width: 420,
          height: 360,
          child: ListView.builder(
            itemCount: models.length,
            itemBuilder: (context, i) => ListTile(
              title: Text(models[i]),
              selected: models[i] == draft.model,
              onTap: () => Navigator.pop(context, models[i]),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.commonCancel),
          ),
        ],
      ),
    );
    if (mounted && selected != null) _modelController.text = selected;
  }

  Future<void> _saveProvider() async {
    if (_saving) return;
    final provider = _draft(save: true);
    if (provider == null) return;
    final notifier = ref.read(aiProvidersProvider.notifier);
    if (_custom) {
      setState(() => _saving = true);
      final makeDefault = _setDefault;
      try {
        await notifier.saveCustom(provider);
        if (makeDefault) notifier.setSelectedProvider(provider.id);
      } catch (_) {
        if (mounted) {
          setState(() => _saving = false);
          _message('无法保存密钥，请解锁系统安全存储后重试。');
        }
        return;
      }
    } else if (widget.providerId == null) {
      notifier.addProvider(provider);
    } else {
      notifier.updateProvider(provider);
    }
    if (mounted) Navigator.pop(context);
  }

  void _testConnection() {
    final provider = _draft();
    if (provider == null) return;
    final l10n = L10n.of(context);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.settingsAiProviderTestConnection),
        content: SizedBox(
          width: 420,
          child: AiStream(
            prompt: generatePromptTest(),
            recipient: provider,
            regenerate: true,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.commonConfirm),
          ),
        ],
      ),
    );
  }
}
