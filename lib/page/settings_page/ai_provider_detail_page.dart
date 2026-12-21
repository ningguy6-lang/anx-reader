import 'package:anx_reader/page/settings_page/ai/surface.dart';
import 'package:anx_reader/widgets/ai/request_error.dart';
import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/ai/protocol_picker.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_endpoint.dart';
import 'package:anx_reader/service/ai/ai_services.dart';
import 'package:anx_reader/service/ai/ai_model_service.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/prompt_generate.dart';
import 'package:anx_reader/widgets/ai/ai_stream.dart';
import 'package:anx_reader/widgets/common/container/filled_container.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

String customAiProviderTitle(L10n l10n, AiProtocol protocol) =>
    '${l10n.settingsAiProviderCustom} ${protocol == AiProtocol.claude ? 'Claude' : 'OpenAI'}';

class AiProviderDetailPage extends ConsumerStatefulWidget {
  final String? providerId; // null for new provider
  final AiProtocol? template;
  final AiProtocol? initialProtocol;
  final AiProvider? preset;
  final bool showApiKeys;

  const AiProviderDetailPage({
    super.key,
    required this.providerId,
    this.template,
    this.initialProtocol,
    this.preset,
    this.showApiKeys = false,
  }) : assert(preset == null || (providerId == null && template == null));

  @override
  ConsumerState<AiProviderDetailPage> createState() =>
      _AiProviderDetailPageState();
}

class _AiProviderDetailPageState extends ConsumerState<AiProviderDetailPage> {
  late TextEditingController _nameController;
  late TextEditingController _urlController;
  late TextEditingController _modelController;
  final _keyController = TextEditingController();
  final _keySection = GlobalKey();
  final _draftId = '$customAiPrefix${const Uuid().v4()}';
  AiProvider? _original;
  Uri? _originalRequest;
  bool _exact = false;
  bool _obscure = true;
  bool _saving = false;
  bool _setDefault = false;
  String? _pendingImageModel;
  String? _suggestedName;
  bool get _zhipu => _original?.id == zhipuPreset.id;
  bool get _custom => widget.providerId == null
      ? _selectedProtocol != AiProtocol.gemini
      : isCustomAiProfile(widget.providerId!);
  bool _reuseForFormat = false;

  void _changeProtocol(AiProtocol next) {
    if (_zhipu || next == _selectedProtocol) return;
    if (!_exact) {
      final url = AiEndpoint.changeProtocol(
        _urlController.text,
        _selectedProtocol,
        next,
      );
      if (url != _urlController.text) _urlController.text = url;
    }
    _selectedProtocol = next;
    if (_suggestedName != null && _nameController.text == _suggestedName) {
      _suggestName();
    }
    _pendingImageModel = null;
    _reuseForFormat = false;
    _isModified = true;
  }

  AiProtocol _selectedProtocol = AiProtocol.openai;
  final _efforts = <(AiProtocol, String), Map<String, String>>{};

  Map<String, String> get _modelEfforts => _efforts.putIfAbsent((
    _selectedProtocol,
    _preview()?.request.toString() ?? _urlController.text.trim(),
  ), () => {});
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
        : widget.preset;

    _nameController = TextEditingController(text: provider?.title ?? '');
    _urlController = TextEditingController(text: provider?.url ?? '');
    _modelController = TextEditingController(text: provider?.model ?? '');
    _original = provider;
    _selectedProtocol =
        provider?.protocol ?? widget.template ?? AiProtocol.openai;
    // Saved custom recipients are exact, regardless of the hostname.
    if (provider != null && _custom) {
      try {
        _originalRequest = AiEndpoint.parse(
          provider.url,
          provider.protocol,
          exact: true,
        ).request;
      } on FormatException {
        // Invalid stored endpoints require a fresh URL and key.
      }
    }
    // Preserve arbitrary paths, while standard endpoints remain editable as bases.
    _exact =
        provider != null &&
        _custom &&
        (_zhipu || _preview()?.request != _originalRequest);
    if (provider != null) _modelEfforts.addAll(provider.savedEfforts);
    _apiKeys = provider?.apiKeys.toList() ?? [];

    if (provider != null && widget.initialProtocol != null) {
      _changeProtocol(widget.initialProtocol!);
    }
    _nameController.addListener(() => setState(() => _isModified = true));
    _urlController.addListener(
      () => setState(() {
        _pendingImageModel = null;
        _reuseForFormat = false;
        _isModified = true;
      }),
    );
    _modelController.addListener(() => setState(() => _isModified = true));
    _keyController.addListener(() => setState(() => _isModified = true));
    if (widget.showApiKeys) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _keySection.currentContext;
        if (mounted && target != null) {
          Scrollable.ensureVisible(target, alignment: 0.16);
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_suggestedName != null ||
        widget.template == null ||
        _original != null) {
      return;
    }
    _suggestName();
  }

  void _suggestName() {
    final title = customAiProviderTitle(L10n.of(context), _selectedProtocol);
    final names = ref.read(aiProvidersProvider).map((p) => p.title).toSet();
    var name = title;
    for (var i = 2; names.contains(name); i++) {
      name = '$title $i';
    }
    _suggestedName = name;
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
    final levels = reasoningOptions(
      identified: searchApi,
      protocol: _selectedProtocol,
      custom: _custom,
      model: _modelController.text,
    ).levels;
    final suffix = _selectedProtocol.suffix;
    final canReuseKey = _canReuseKey(endpoint);
    final zh = l10n.chinese;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    Widget section(String title, List<Widget> fields) => AiGroup(
      title: title,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: fields,
          ),
        ),
      ],
    );
    return Scaffold(
      backgroundColor: colors.surface,
      appBar: AppBar(
        title: Text(
          _zhipu
              ? l10n.aiZhipuProvider
              : provider?.title ??
                    (widget.template == null
                        ? l10n.settingsAiProvidersAdd
                        : customAiProviderTitle(l10n, _selectedProtocol)),
          overflow: TextOverflow.ellipsis,
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  if (provider != null || _custom) ...[
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _saving ? null : _testConnection,
                        child: Text(
                          l10n.settingsAiProviderTestConnection,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: FilledButton(
                      onPressed: _saving || !(_isModified || _custom)
                          ? null
                          : _saveProvider,
                      child: Text(l10n.commonSave),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      body: SafeArea(
        child: AiPane(
          maxWidth: 668,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              section(zh ? '连接信息' : 'Connection', [
                // Provider Name
                TextField(
                  controller: _nameController,
                  decoration: InputDecoration(
                    labelText: l10n.settingsAiProviderName,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),

                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            zh ? '接口类型' : 'API format',
                            style: theme.textTheme.titleSmall,
                          ),
                          Text(
                            _selectedProtocol == AiProtocol.gemini
                                ? 'Google Gemini'
                                : _exact
                                ? (zh ? '按完整地址发送' : 'Exact address')
                                : '/v1$suffix',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: AiProtocolPicker(
                        key: const ValueKey('provider-protocol'),
                        selected: _selectedProtocol,
                        includeGemini:
                            widget.template == null &&
                            (provider == null ||
                                provider.protocol == AiProtocol.gemini),
                        fixed: _zhipu || provider?.id == 'gemini',
                        onSelected: _saving
                            ? null
                            : (next) => setState(() => _changeProtocol(next)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // API URL
                TextField(
                  controller: _urlController,
                  readOnly: _zhipu,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: l10n.settingsAiProviderUrl,
                    border: const OutlineInputBorder(),
                    hintText: _custom
                        ? 'https://api.example.com/v1${_exact ? suffix : ''}'
                        : null,
                    helperText: _zhipu
                        ? null
                        : _custom
                        ? endpoint?.request.toString() ?? '/v1$suffix'
                        : null,
                    helperMaxLines: 3,
                  ),
                ),
                if (_custom) ...[
                  if (endpoint?.request.scheme == 'http')
                    Text(
                      'HTTP 会明文传输密钥和请求内容，远程服务请使用 HTTPS。',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  if (!_zhipu)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.aiExactUrl),
                      subtitle: Text(
                        _exact ? l10n.aiExactHint : l10n.aiBaseHint,
                      ),
                      value: _exact,
                      onChanged: (v) => setState(() {
                        _exact = v;
                        _reuseForFormat = false;
                        _pendingImageModel = null;
                        _isModified = true;
                      }),
                    ),
                  if (_canRebind(endpoint))
                    CheckboxListTile(
                      key: const ValueKey('reuse-format-key'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        zh ? '将原密钥用于这个接口' : 'Use the saved key for this format',
                      ),
                      subtitle: Text(
                        '${endpoint!.request.origin}${endpoint.request.path}',
                      ),
                      value: _reuseForFormat,
                      onChanged: (value) =>
                          setState(() => _reuseForFormat = value == true),
                    ),
                  const SizedBox(height: 12),
                  TextField(
                    key: _keySection,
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
                          ? _canRebind(endpoint)
                                ? '可勾选沿用原密钥，或在这里填写新密钥'
                                : '请求地址已更改，请重新填写密钥'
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
                if (!_custom) ...[
                  AiHeading(
                    l10n.settingsAiProviderApiKeys,
                    key: _keySection,
                    action: TextButton.icon(
                      key: const ValueKey("ai-add-key"),
                      onPressed: _addApiKey,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: Text(l10n.settingsAiProviderAddKey),
                    ),
                  ),
                  if (_apiKeys.isEmpty)
                    Text(
                      l10n.settingsAiProviderNoValidKeys,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    )
                  else
                    for (final (index, key) in _apiKeys.indexed)
                      KeyedSubtree(
                        key: ValueKey(key.id),
                        child: _buildApiKeyTile(key, index),
                      ),
                ],
              ]),
              section(zh ? '对话模型' : 'Chat model', [
                LayoutBuilder(
                  builder: (context, size) {
                    final model = TextField(
                      controller: _modelController,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: l10n.settingsAiProviderModel,
                        hintText: _custom ? '手动填写模型 ID' : null,
                        border: const OutlineInputBorder(),
                      ),
                    );
                    if (_selectedProtocol == AiProtocol.gemini) return model;
                    final fetch = OutlinedButton.icon(
                      onPressed: _isFetchingModels ? null : _fetchModels,
                      icon: _isFetchingModels
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.list_alt_rounded, size: 18),
                      label: Text(l10n.settingsAiProviderFetchModels),
                    );
                    if (size.maxWidth <
                        MediaQuery.textScalerOf(context).scale(370)) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [model, const SizedBox(height: 8), fetch],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: model),
                        const SizedBox(width: 12),
                        fetch,
                      ],
                    );
                  },
                ),
                if (provider?.enabled != false)
                  TextButton.icon(
                    onPressed:
                        _saving ||
                            (_pendingImageModel == null &&
                                _modelController.text.trim().isEmpty)
                        ? null
                        : () => _markImageModel(
                            _pendingImageModel == null
                                ? _modelController.text.trim()
                                : null,
                          ),
                    icon: Icon(
                      _pendingImageModel == null
                          ? Icons.image_outlined
                          : Icons.undo,
                      size: 18,
                    ),
                    label: Text(
                      _pendingImageModel == null
                          ? l10n.aiSetDefaultImageModel
                          : '${l10n.aiDefaultImageModel} · $_pendingImageModel',
                    ),
                  ),
                const SizedBox(height: 16),

                if (!_custom &&
                    searchApi?.suggestion != null &&
                    !searchApi!.supports(_modelController.text.trim()))
                  TextButton.icon(
                    onPressed: () =>
                        _modelController.text = searchApi.suggestion!,
                    icon: const Icon(Icons.public, size: 18),
                    label: Text(
                      '${l10n.aiWebSwitch} → ${searchApi.suggestion}',
                    ),
                  ),
                if (levels.isNotEmpty)
                  ThinkingControl(
                    custom: _custom,
                    settings: true,
                    model: _modelController.text.trim(),
                    levels: levels,
                    selected: AiReasoningEffort.fromCode(
                      _modelEfforts[_modelController.text.trim()],
                    ),
                    onChanged: (effort) => setState(() {
                      final model = _modelController.text.trim();
                      if (effort == AiReasoningEffort.auto) {
                        _modelEfforts.remove(model);
                      } else {
                        _modelEfforts[model] = effort.code;
                      }
                      _isModified = true;
                    }),
                  ),
                if (provider?.enabled != false &&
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
                    onChanged: (v) => setState(() {
                      _setDefault = v;
                      _isModified = true;
                    }),
                  ),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildApiKeyTile(AiApiKey apiKey, int index) {
    final l10n = L10n.of(context);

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
                      _apiKeys[index] = _apiKeys[index].copyWith(
                        enabled: value,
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
            _KeyField(
              initialValue: apiKey.key,
              onChanged: (value) {
                _apiKeys[index] = _apiKeys[index].copyWith(key: value);
                if (!_isModified) setState(() => _isModified = true);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addApiKey() async {
    final l = L10n.of(context);
    final form = GlobalKey<FormState>();
    var label = '';
    var value = '';
    final result = await showDialog<AiApiKey>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) {
        void submit() {
          if (!form.currentState!.validate()) return;
          Navigator.pop(
            dialog,
            AiApiKey(
              id: const Uuid().v4(),
              key: value,
              label: label.isEmpty ? null : label,
              createdAt: DateTime.now(),
            ),
          );
        }

        return AlertDialog(
          scrollable: true,
          title: Text(l.settingsAiProviderAddKey),
          content: SizedBox(
            width: 420,
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _KeyField(
                    onChanged: (text) => value = text.trim(),
                    autofocus: true,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    onChanged: (text) => label = text.trim(),
                    onFieldSubmitted: (_) => submit(),
                    decoration: InputDecoration(
                      labelText: l.settingsAiProviderKeyLabel,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(l.commonCancel),
            ),
            FilledButton(onPressed: submit, child: Text(l.commonConfirm)),
          ],
        );
      },
    );
    if (result != null && mounted) {
      setState(() {
        _apiKeys.add(result);
        _isModified = true;
      });
    }
  }

  Future<void> _deleteApiKey(int index) async {
    final l = L10n.of(context);
    final key = _apiKeys[index];
    final name = key.label?.isNotEmpty == true
        ? key.label
        : 'API Key ${index + 1}';
    final confirmed = await confirmAiChange(
      context,
      l.chinese ? '删除「$name」？' : 'Delete “$name”?',
      l.commonDelete,
    );
    if (!mounted || !confirmed) return;
    setState(() {
      _apiKeys.removeWhere((k) => k.id == key.id);
      _isModified = true;
    });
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

  // A format change may reuse an existing credential only after explicit
  // consent, for the same service and the exact expected sibling route.
  bool _canRebind(AiEndpoint? endpoint) {
    final original = _original;
    if (!_custom ||
        original == null ||
        !original.hasValidKey ||
        original.protocol == _selectedProtocol ||
        endpoint == null ||
        _originalRequest == null ||
        endpoint.request.origin != _originalRequest!.origin) {
      return false;
    }
    return endpoint.request.toString() ==
        AiEndpoint.changeProtocol(
          _originalRequest!.toString(),
          original.protocol,
          _selectedProtocol,
        );
  }

  bool _canReuseKey(AiEndpoint? endpoint) =>
      _original?.hasValidKey == true &&
      endpoint != null &&
      ((_original?.protocol == _selectedProtocol &&
              endpoint.request == _originalRequest) ||
          (_reuseForFormat && _canRebind(endpoint)));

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
    if (!_custom && _selectedProtocol != AiProtocol.gemini && url.isNotEmpty) {
      try {
        AiEndpoint.parse(url, _selectedProtocol);
      } on FormatException catch (e) {
        _message(e.message);
        return null;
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
      reasoningEffort: AiReasoningEffort.fromCode(_modelEfforts[model]),
      modelEfforts: Map.unmodifiable(_modelEfforts),
      keyIndex: 0,
    );
    if (!save && !provider.hasValidKey) {
      _message(l10n.settingsAiProviderNoValidKeys);
      return null;
    }
    return provider;
  }

  void _markImageModel(String? model) {
    setState(() {
      _pendingImageModel = model;
      _isModified = true;
    });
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
        providerId: draft.id,
        url: draft.url,
        apiKey: draft.currentApiKey!,
        protocol: draft.protocol,
        exact: _custom,
      );
    } catch (e) {
      if (mounted) {
        _message(
          l10n.settingsAiProviderFetchModelsFailed(aiRequestError(l10n, e)),
        );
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
              trailing: _original?.enabled == false
                  ? null
                  : IconButton(
                      tooltip: l10n.aiSetDefaultImageModel,
                      icon: const Icon(Icons.image_outlined),
                      onPressed: () {
                        _markImageModel(models[i]);
                        Navigator.pop(context);
                      },
                    ),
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
    var savedId = provider.id;
    final imageModel = _pendingImageModel;
    final makeDefault = _setDefault;
    if (_custom) {
      setState(() => _saving = true);
      try {
        await notifier.saveCustom(provider);
      } catch (_) {
        if (mounted) {
          setState(() => _saving = false);
          _message('无法保存密钥，请解锁系统安全存储后重试。');
        }
        return;
      }
    } else if (widget.providerId == null) {
      savedId = notifier.addProvider(provider);
    } else {
      notifier.updateProvider(provider);
    }
    if (makeDefault) notifier.setSelectedProvider(savedId);
    if (imageModel != null) {
      final saved = notifier.getProviderById(savedId);
      if (mounted) setState(() => _saving = true);
      if (saved == null ||
          !await notifier.setDefaultImageModel((
            account: saved,
            model: imageModel,
          ))) {
        if (mounted) {
          _message('供应商已保存，默认生图模型保存失败，请在 AI 设置中重新选择。');
          Navigator.pop(context);
        }
        return;
      }
    }
    if (mounted) Navigator.pop(context);
  }

  void _testConnection() {
    final provider = _draft();
    if (provider == null) return;
    showAiConnectionTest(context, provider);
  }
}

class _KeyField extends StatefulWidget {
  const _KeyField({
    this.initialValue,
    this.autofocus = false,
    required this.onChanged,
  });
  final String? initialValue;
  final bool autofocus;
  final ValueChanged<String> onChanged;

  @override
  State<_KeyField> createState() => _KeyFieldState();
}

class _KeyFieldState extends State<_KeyField> {
  bool obscure = true;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    return TextFormField(
      initialValue: widget.initialValue,
      onChanged: widget.onChanged,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      autofocus: widget.autofocus,
      textInputAction: TextInputAction.next,
      validator: (text) =>
          text == null || text.trim().isEmpty || text.trim() == 'YOUR_API_KEY'
          ? l.settingsAiProviderNoValidKeys
          : null,
      decoration: InputDecoration(
        labelText: 'API Key',
        border: const OutlineInputBorder(),
        errorMaxLines: 3,
        suffixIcon: IconButton(
          tooltip: l.chinese
              ? (obscure ? '显示密钥' : '隐藏密钥')
              : (obscure ? 'Show API key' : 'Hide API key'),
          icon: Icon(
            obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
          ),
          onPressed: () => setState(() => obscure = !obscure),
        ),
      ),
    );
  }
}

void showAiConnectionTest(BuildContext context, AiProvider provider) {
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
