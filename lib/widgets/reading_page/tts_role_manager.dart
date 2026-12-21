import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/models/tts_voice.dart';
import 'package:anx_reader/service/tts/narration_tts.dart';
import 'package:anx_reader/service/tts/tts_handler.dart';
import 'package:anx_reader/service/tts/tts_role_book.dart';
import 'package:anx_reader/widgets/reading_page/tts_role_aliases.dart';
import 'package:flutter/material.dart';

class TtsRoleManagerButton extends StatelessWidget {
  const TtsRoleManagerButton({super.key, required this.book});
  final Book book;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Prefs(),
    builder: (context, _) {
      final prefs = Prefs();
      if (prefs.ttsRoleMode(prefs.ttsService) == TtsRoleMode.off) {
        return const SizedBox.shrink();
      }
      return TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 20),
        ),
        onPressed: () {
          final handler = TtsHandler();
          final tts = handler.tts;
          final scope = tts.roleBook;
          if (scope == null ||
              scope.bookKey != book.privacyKey ||
              scope.serviceId != prefs.ttsService) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(L10n.of(context).commonError)),
            );
            return;
          }
          showModalBottomSheet<void>(
            context: context,
            useSafeArea: true,
            isScrollControlled: true,
            constraints: const BoxConstraints(maxWidth: 580),
            builder: (context) => Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: FractionallySizedBox(
                heightFactor: .88,
                child: TtsRoleManager(
                  title: book.title,
                  book: scope,
                  tts: tts,
                  pause: handler.pause,
                ),
              ),
            ),
          );
        },
        child: Row(
          children: [
            const Icon(Icons.people_outline),
            const SizedBox(width: 10),
            Expanded(child: Text(L10n.of(context).ttsRoleManage)),
            const Icon(Icons.chevron_right),
          ],
        ),
      );
    },
  );
}

String ttsRoleDisplayName(L10n l, String name) => switch (name) {
  narratorRole => l.ttsRoleNarrator,
  'voice1' => '${l.ttsRoleVoice} 1',
  'voice2' => '${l.ttsRoleVoice} 2',
  _ => name,
};

String _voiceName(L10n l, Map<String, TtsVoice> voices, String? id) {
  if (id == null || id.isEmpty) return l.ttsRoleAuto;
  final voice = voices[id];
  return voice == null || voice.name.isEmpty ? id : voice.name;
}

class TtsRoleManager extends StatefulWidget {
  const TtsRoleManager({
    super.key,
    required this.title,
    required this.book,
    required this.tts,
    required this.pause,
  });

  final String title;
  final TtsRoleBook book;
  final NarrationTts tts;
  final Future<void> Function() pause;

  @override
  State<TtsRoleManager> createState() => _TtsRoleManagerState();
}

class _TtsRoleManagerState extends State<TtsRoleManager> {
  final _search = TextEditingController();
  late Future<List<TtsRoleProfile>> _roles;
  Map<String, TtsVoice>? _voices;

  @override
  void initState() {
    super.initState();
    widget.book.addListener(_reload);
    _roles = widget.book.load();
    _loadVoices();
  }

  @override
  void dispose() {
    widget.book.removeListener(_reload);
    _search.dispose();
    super.dispose();
  }

  void _reload() {
    final roles = widget.book.load();
    setState(() {
      _roles = roles;
    });
  }

  Future<void> _loadVoices() async {
    try {
      final voices = await widget.tts.getVoices().timeout(
        const Duration(seconds: 12),
      );
      if (mounted) {
        setState(
          () => _voices = {
            for (final v in voices)
              if (v.shortName.isNotEmpty) v.shortName: v,
          },
        );
      }
    } catch (_) {
      if (mounted) setState(() => _voices = {});
    }
  }

  Future<void> _edit(
    Map<String, TtsRoleProfile> roles, [
    TtsRoleProfile? role,
  ]) async {
    final voices = _voices;
    if (voices == null) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => _RoleEditor(
        manager: widget,
        role: role,
        names: {...roles.keys, ...roles.values.expand((item) => item.aliases)},
        voices: voices,
      ),
    );
    if (saved == true && mounted) {
      _search.clear();
      setState(() {});
    }
  }

  Future<void> _aliases(
    Map<String, TtsRoleProfile> roles,
    TtsRoleProfile primary,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => TtsRoleAliases(
        primary: primary,
        roles: roles,
        label: (name) => ttsRoleDisplayName(L10n.of(context), name),
        onSave: (add, split) async {
          final tts = widget.tts;
          final book = widget.book;
          if (!identical(tts.roleBook, book) ||
              tts.backend.serviceId != book.serviceId) {
            throw StateError('Reader changed');
          }
          await book.editAliases(primary.name, add: add, split: split);
          if (identical(tts.roleBook, book)) await tts.changeRoles();
        },
      ),
    );
    if (saved == true && mounted) {
      _search.clear();
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final engine = widget.tts.backend;
    final voices = _voices;
    return SafeArea(
      top: false,
      child: FutureBuilder(
        future: _roles,
        builder: (context, snapshot) {
          final roles = {
            narratorRole: const TtsRoleProfile(narratorRole),
            for (final role in snapshot.data ?? const <TtsRoleProfile>[])
              role.name: role,
          };
          final query = _search.text.trim().toLowerCase();
          final matches = roles.values
              .where(
                (role) =>
                    ttsRoleDisplayName(
                      l,
                      role.name,
                    ).toLowerCase().contains(query) ||
                    role.aliases.any(
                      (name) => name.toLowerCase().contains(query),
                    ),
              )
              .toList();
          final ready = snapshot.hasData && voices != null;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(20, 12, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l.ttsRoleManage,
                            style: theme.textTheme.titleLarge,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            [
                              engine.getLabel(context),
                              widget.title,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: l.ttsRoleAdd,
                      icon: const Icon(Icons.person_add_alt_1_outlined),
                      onPressed: ready ? () => _edit(roles) : null,
                    ),
                    const CloseButton(),
                  ],
                ),
              ),
              if (voices == null || !snapshot.hasData && !snapshot.hasError)
                const LinearProgressIndicator()
              else
                const Divider(height: 1),
              if (snapshot.hasError)
                TextButton.icon(
                  onPressed: _reload,
                  icon: const Icon(Icons.refresh),
                  label: Text(l.commonRetry),
                )
              else if (snapshot.hasData)
                Expanded(
                  child: ListView.builder(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemCount: 1 + matches.length,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l.ttsRoleBookHint,
                                style: theme.textTheme.bodyMedium,
                              ),
                              if (voices != null && voices.isEmpty)
                                TextButton.icon(
                                  icon: const Icon(Icons.refresh),
                                  label: Text(l.settingsNarrateNoVoicesFound),
                                  onPressed: () {
                                    setState(() => _voices = null);
                                    _loadVoices();
                                  },
                                ),
                              if (roles.length > 6 ||
                                  _search.text.isNotEmpty ||
                                  roles.values.any(
                                    (role) => role.aliases.isNotEmpty,
                                  ))
                                Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: TextField(
                                    controller: _search,
                                    decoration: InputDecoration(
                                      prefixIcon: const Icon(Icons.search),
                                      hintText: l.ttsRoleName,
                                    ),
                                    onChanged: (_) => setState(() {}),
                                  ),
                                ),
                              if (matches.isEmpty) Text(l.commonNone),
                            ],
                          ),
                        );
                      }
                      final role = matches[index - 1];
                      final name = ttsRoleDisplayName(l, role.name);
                      final voice = _voiceName(
                        l,
                        voices ?? const {},
                        role.voice ?? engine.getSelectedVoice(),
                      );
                      return ListTile(
                        key: ValueKey('role-${role.name}'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                        ),
                        leading: CircleAvatar(
                          child: role.name == narratorRole
                              ? const Icon(Icons.mic_none_outlined)
                              : Text(name.characters.first.toUpperCase()),
                        ),
                        title: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          [
                            voice,
                            ...role.aliases.map(
                              (alias) => ttsRoleDisplayName(l, alias),
                            ),
                            if (role.prompt.isNotEmpty) role.prompt,
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: role.name == narratorRole
                            ? Icon(
                                role.customized
                                    ? Icons.tune
                                    : Icons.chevron_right,
                              )
                            : ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 114,
                                ),
                                child: TextButton(
                                  key: ValueKey('aliases-${role.name}'),
                                  onPressed: () => _aliases(roles, role),
                                  child: Text(
                                    l.ttsRoleAliases,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                        onTap: ready ? () => _edit(roles, role) : null,
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _RoleEditor extends StatefulWidget {
  const _RoleEditor({
    required this.manager,
    required this.role,
    required this.names,
    required this.voices,
  });
  final TtsRoleManager manager;
  final TtsRoleProfile? role;
  final Set<String> names;
  final Map<String, TtsVoice> voices;

  @override
  State<_RoleEditor> createState() => _RoleEditorState();
}

class _RoleEditorState extends State<_RoleEditor> {
  final _name = TextEditingController();
  late final _prompt = TextEditingController(text: widget.role?.prompt);
  late String? _voice = widget.role?.voiceOverride;
  NarrationTts get _tts => widget.manager.tts;
  bool get _current =>
      mounted &&
      identical(_tts.roleBook, widget.manager.book) &&
      widget.manager.book.serviceId == _tts.backend.serviceId;
  bool _saving = false;
  Object? _sample;
  String? _error;
  String? _nameError;

  TtsRoleProfile get _draft {
    final role = widget.role ?? TtsRoleProfile(_name.text.trim());
    final text = _prompt.text.trim();
    return role.edit(_voice, text == role.autoPrompt ? null : text);
  }

  @override
  void dispose() {
    if (_sample != null) unawaited(_tts.stopRolePreview());
    _name.dispose();
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _stop() async {
    if (_sample == null) return;
    setState(() => _sample = null);
    await _tts.stopRolePreview();
  }

  Future<void> _listen() async {
    if (_sample != null) return _stop();
    final l = L10n.of(context);
    final token = Object();
    setState(() {
      _error = null;
      _sample = token;
    });
    try {
      if (!_current) throw StateError('Reader changed');
      final sample = _draft.render(
        l.ttsRoleSample,
        _tts.backend.getSelectedVoice(),
      );
      if (_tts.isPlaying) await widget.manager.pause();
      if (!_current || _sample != token) return;
      await _tts.previewRole(sample);
    } catch (error) {
      if (mounted && _sample == token) {
        _error = error is AiPrivacyDenied
            ? l.privacyBlocked(AiData.bookText)
            : l.ttsPlaybackFailed;
      }
    } finally {
      if (mounted && _sample == token) setState(() => _sample = null);
    }
  }

  Future<void> _chooseVoice() async {
    await _stop();
    if (!mounted) return;
    final result = await showDialog<String>(
      context: context,
      builder: (context) => _VoicePicker(
        voices: widget.voices,
        selected: _voice,
        defaultVoice: widget.role?.autoVoice ?? _tts.backend.getSelectedVoice(),
      ),
    );
    if (mounted && result != null) {
      setState(() {
        _voice = result.isEmpty ? null : result;
        _error = null;
      });
    }
  }

  Future<void> _save({bool remove = false}) async {
    final l = L10n.of(context);
    final draft = _draft;
    if (widget.role == null) {
      if (draft.name.isEmpty) {
        setState(() => _nameError = l.commonInputCannotBeEmpty);
        return;
      }
      if (draft.name == l.ttsRoleNarrator ||
          widget.names.contains(draft.name)) {
        setState(() => _nameError = l.ttsRoleNameUsed);
        return;
      }
    }
    setState(() => _saving = true);
    try {
      await _stop();
      if (!_current) throw StateError('Reader changed');
      if (remove) {
        await widget.manager.book.remove(draft.name);
      } else {
        await widget.manager.book.save(draft);
      }
      if (identical(_tts.roleBook, widget.manager.book)) {
        await _tts.changeRoles();
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = l.commonError;
          _saving = false;
        });
      }
    }
  }

  Future<void> _delete() async {
    await _stop();
    if (!mounted) return;
    final l = L10n.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.commonDelete),
        content: Text(ttsRoleDisplayName(l, widget.role!.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.commonDelete),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _save(remove: true);
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final role = widget.role;
    final engine = _tts.backend;
    final voice = _voiceName(
      l,
      widget.voices,
      _voice ?? role?.autoVoice ?? engine.getSelectedVoice(),
    );
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: Row(
          children: [
            Expanded(
              child: Text(
                role == null ? l.ttsRoleAdd : ttsRoleDisplayName(l, role.name),
              ),
            ),
            if (role != null && role.name != narratorRole)
              IconButton(
                tooltip: l.commonDelete,
                onPressed: _saving ? null : _delete,
                icon: const Icon(Icons.delete_outline),
              ),
          ],
        ),
        content: SizedBox(
          width: 390,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (role == null)
                TextField(
                  key: const ValueKey('role-name'),
                  controller: _name,
                  maxLength: 40,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: l.ttsRoleName,
                    errorText: _nameError,
                  ),
                  onChanged: (_) {
                    if (_nameError != null) setState(() => _nameError = null);
                  },
                ),
              ListTile(
                key: const ValueKey('role-voice'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.graphic_eq),
                title: Text(l.ttsRoleVoice),
                subtitle: Text(
                  voice,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _saving ? null : _chooseVoice,
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('role-prompt'),
                controller: _prompt,
                maxLength: 320,
                minLines: 2,
                maxLines: 5,
                enabled: !_saving,
                onChanged: (_) => _stop(),
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: l.ttsRolePrompt,
                  helperText: engine.supportsVoicePrompt
                      ? null
                      : l.ttsRoleNoPrompt,
                  helperMaxLines: 5,
                ),
              ),
              const SizedBox(height: 8),
              Text(l.ttsRoleSample, style: theme.textTheme.bodyMedium),
              if (engine.serviceId != 'system')
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    l.ttsCloudNotice,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('role-preview'),
                onPressed: _saving ? null : _listen,
                icon: Icon(_sample == null ? Icons.play_arrow : Icons.stop),
                label: Text(_sample == null ? l.ttsRolePreview : l.readerStop),
              ),
              if (_error != null)
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ),
        ),
        actions: [
          if (role != null)
            TextButton(
              onPressed: _saving
                  ? null
                  : () {
                      _stop();
                      setState(() {
                        _voice = null;
                        _prompt.text = role.autoPrompt;
                        _error = null;
                      });
                    },
              child: Text(l.commonReset),
            ),
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            onPressed: _saving ? null : () => _save(),
            child: Text(_saving ? l.commonSaving : l.commonSave),
          ),
        ],
      ),
    );
  }
}

class _VoicePicker extends StatefulWidget {
  const _VoicePicker({
    required this.voices,
    required this.selected,
    required this.defaultVoice,
  });
  final Map<String, TtsVoice> voices;
  final String? selected;
  final String defaultVoice;
  @override
  State<_VoicePicker> createState() => _VoicePickerState();
}

class _VoicePickerState extends State<_VoicePicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final voices = {...widget.voices};
    for (final id in [widget.defaultVoice, widget.selected]) {
      if (id != null && id.isNotEmpty) {
        voices.putIfAbsent(
          id,
          () => TtsVoice(shortName: id, name: id, locale: ''),
        );
      }
    }
    final options = voices.values
        .where(
          (v) => [
            v.name,
            v.shortName,
            v.locale,
            v.gender,
          ].join(' ').toLowerCase().contains(_query),
        )
        .toList();
    return Dialog(
      child: SizedBox(
        width: 410,
        height: 480,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 10, 8, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l.ttsRoleVoice,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
            ),
            if (voices.length > 6)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  decoration: InputDecoration(
                    hintText: l.contextMenuSearch,
                    prefixIcon: const Icon(Icons.search),
                  ),
                  onChanged: (text) =>
                      setState(() => _query = text.trim().toLowerCase()),
                ),
              ),
            Expanded(
              child: ListView.builder(
                itemCount: 1 + options.length,
                itemBuilder: (context, index) {
                  final v = index == 0 ? null : options[index - 1];
                  final selected = widget.selected == v?.shortName;
                  final description = v == null
                      ? _voiceName(l, voices, widget.defaultVoice)
                      : [
                          if (v.locale.isNotEmpty) v.locale,
                          if (v.gender.isNotEmpty)
                            switch (v.gender.toLowerCase()) {
                              'female' => l.settingsNarrateVoiceModelFemale,
                              'male' => l.settingsNarrateVoiceModelMale,
                              _ => v.gender,
                            },
                          if (v.name != v.shortName) v.shortName,
                        ].join(' · ');
                  return ListTile(
                    key: ValueKey('voice-${v?.shortName ?? ''}'),
                    selected: selected,
                    title: Text(
                      v == null
                          ? l.ttsRoleAuto
                          : _voiceName(l, voices, v.shortName),
                    ),
                    subtitle:
                        description.isEmpty || description == l.ttsRoleAuto
                        ? null
                        : Text(description),
                    trailing: selected ? const Icon(Icons.check) : null,
                    onTap: () => Navigator.pop(context, v?.shortName ?? ''),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
