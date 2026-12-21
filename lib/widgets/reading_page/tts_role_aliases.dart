import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:flutter/material.dart';

/// Edit the names of one primary character. Changes are committed together
/// so cancelling the dialog leaves both the cast and pending audio alone.
class TtsRoleAliases extends StatefulWidget {
  const TtsRoleAliases({
    super.key,
    required this.primary,
    required this.roles,
    required this.label,
    required this.onSave,
  });

  final TtsRoleProfile primary;
  final Map<String, TtsRoleProfile> roles;
  final String Function(String name) label;
  final Future<void> Function(Set<String> add, Set<String> split) onSave;

  @override
  State<TtsRoleAliases> createState() => _TtsRoleAliasesState();
}

class _TtsRoleAliasesState extends State<TtsRoleAliases> {
  final _input = TextEditingController();
  late final _names = {...widget.primary.aliases};
  late final _others = widget.roles.values
      .where(
        (role) => role.name != narratorRole && role.name != widget.primary.name,
      )
      .toList();
  String _filter = '';
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  bool _add() {
    final l = L10n.of(context);
    final name = _input.text.trim();
    if (!validRoleName(name) ||
        name == widget.primary.name ||
        name == l.ttsRoleNarrator ||
        _names.contains(name)) {
      setState(
        () => _error = name.isEmpty
            ? l.commonInputCannotBeEmpty
            : l.ttsRoleNameUsed,
      );
      return false;
    }
    setState(() {
      _names.add(name);
      _input.clear();
      _error = null;
    });
    return true;
  }

  Future<void> _save() async {
    if (_input.text.trim().isNotEmpty && !_add()) return;
    final added = _names.difference(widget.primary.aliases);
    final split = widget.primary.aliases.difference(_names);
    if (added.isEmpty && split.isEmpty) {
      Navigator.pop(context);
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.onSave(added, split);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = L10n.of(context).commonError;
        });
      }
    }
  }

  Widget _fields(BuildContext context) {
    final l = L10n.of(context);
    final owner = _others
        .where((role) => role.aliases.contains(_input.text.trim()))
        .firstOrNull;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.ttsAliasHint, style: Theme.of(context).textTheme.bodyMedium),
          if (_names.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final name in _names)
                    InputChip(
                      key: ValueKey('alias-$name'),
                      label: Text(
                        widget.label(name),
                        overflow: TextOverflow.ellipsis,
                      ),
                      deleteButtonTooltipMessage: l.ttsAliasSplit,
                      onDeleted: () => setState(() => _names.remove(name)),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('alias-input'),
            controller: _input,
            maxLength: 40,
            onSubmitted: (_) => _add(),
            onChanged: (_) => setState(() => _error = null),
            decoration: InputDecoration(
              labelText: l.ttsAliasAdd,
              border: const OutlineInputBorder(),
              errorText: _error,
              helperText: owner == null
                  ? null
                  : [
                      widget.label(owner.name),
                      widget.label(widget.primary.name),
                    ].join(' → '),
              suffixIcon: IconButton(
                tooltip: l.ttsAliasAdd,
                onPressed: _add,
                icon: const Icon(Icons.add),
              ),
            ),
          ),
          if (_others.isNotEmpty)
            Text(
              l.ttsAliasMerge,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          if (_others.length > 6)
            TextField(
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: l.contextMenuSearch,
              ),
              onChanged: (value) =>
                  setState(() => _filter = value.trim().toLowerCase()),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final items = _others
        .where(
          (role) => [
            role.name,
            ...role.aliases,
          ].any((name) => widget.label(name).toLowerCase().contains(_filter)),
        )
        .toList();
    return PopScope(
      canPop: !_saving,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        child: SizedBox(
          width: 420,
          height: 540,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    [
                      widget.label(widget.primary.name),
                      l.ttsRoleAliases,
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ),
              Expanded(
                child: AbsorbPointer(
                  absorbing: _saving,
                  child: ListView.builder(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemCount: items.length + 1,
                    itemBuilder: (context, index) {
                      if (index == 0) return _fields(context);
                      final role = items[index - 1];
                      return CheckboxListTile(
                        key: ValueKey('merge-${role.name}'),
                        title: Text(widget.label(role.name)),
                        subtitle: role.aliases.isEmpty
                            ? null
                            : Text(role.aliases.map(widget.label).join(' · ')),
                        value: _names.contains(role.name),
                        onChanged: (checked) => setState(() {
                          if (checked == true) {
                            _names.add(role.name);
                          } else {
                            _names.remove(role.name);
                          }
                        }),
                      );
                    },
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: _saving ? null : () => Navigator.pop(context),
                      child: Text(l.commonCancel),
                    ),
                    FilledButton(
                      onPressed: _saving ? null : _save,
                      child: Text(_saving ? l.commonSaving : l.commonSave),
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
