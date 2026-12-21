import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/tts_handler.dart';
import 'package:anx_reader/widgets/reading_page/tts_role_manager.dart';
import 'package:flutter/material.dart';

class TtsSpeakerControl extends StatefulWidget {
  const TtsSpeakerControl({
    super.key,
    required this.handler,
    this.compact = false,
  });
  final TtsHandler handler;
  final bool compact;

  @override
  State<TtsSpeakerControl> createState() => _TtsSpeakerControlState();
}

class _TtsSpeakerControlState extends State<TtsSpeakerControl> {
  bool _picking = false;

  Future<void> _choose(TtsSpeaking turn) async {
    if (_picking) return;
    _picking = true;
    try {
      await widget.handler.chooseSpeaker(turn, (roles) async {
        if (!mounted) return null;
        return showDialog<String>(
          context: context,
          builder: (_) => _SpeakerPicker(turn: turn, roles: roles),
        );
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(L10n.of(context).commonError)));
      }
    } finally {
      _picking = false;
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.handler.tts.currentSpeaker,
    builder: (context, turn, _) {
      if (turn == null) return const SizedBox.shrink();
      final l = L10n.of(context);
      final name = ttsRoleDisplayName(l, turn.part.speaker);
      return Tooltip(
        message: l.ttsChangeSpeaker,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: widget.compact ? 192 : 380),
          child: FilledButton.tonal(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              elevation: widget.compact ? 2 : 0,
            ),
            onPressed: () => _choose(turn),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.record_voice_over_outlined, size: 18),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    widget.compact ? name : '${l.ttsCurrentSpeaker} · $name',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.swap_horiz, size: 18),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _SpeakerPicker extends StatefulWidget {
  const _SpeakerPicker({required this.turn, required this.roles});
  final TtsSpeaking turn;
  final List<TtsSpeakerChoice> roles;

  @override
  State<_SpeakerPicker> createState() => _SpeakerPickerState();
}

class _SpeakerPickerState extends State<_SpeakerPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final current = widget.turn.part.speaker;
    final filter = _query.toLowerCase();
    String label(String name) => ttsRoleDisplayName(l, name);
    Iterable<String> names(TtsSpeakerChoice role) => [
      label(role.name),
      ...role.aliases.map(label),
    ].map((s) => s.toLowerCase());
    final matches = widget.roles
        .where((role) => names(role).any((s) => s.contains(filter)))
        .toList();
    final canAdd =
        validRoleName(_query) &&
        !matches.any((role) => names(role).contains(filter));
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 420,
        height: 480,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 8, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l.ttsChangeSpeaker,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                itemCount: 1 + matches.length + (canAdd ? 1 : 0),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.turn.part.text,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            l.ttsSpeakerHint,
                            style: theme.textTheme.bodySmall,
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            onChanged: (value) =>
                                setState(() => _query = value.trim()),
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              hintText: l.ttsSpeakerSearch,
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  if (index > matches.length) {
                    return ListTile(
                      leading: const Icon(Icons.person_add_alt),
                      title: Text('${l.ttsRoleAdd} · $_query'),
                      onTap: () => Navigator.pop(context, _query),
                    );
                  }
                  final role = matches[index - 1];
                  final selected = role.name == current;
                  return ListTile(
                    selected: selected,
                    leading: Icon(
                      role.name == narratorRole
                          ? Icons.menu_book
                          : Icons.person_outline,
                    ),
                    title: Text(label(role.name)),
                    subtitle: role.aliases.isEmpty
                        ? null
                        : Text(
                            role.aliases.map(label).join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                    trailing: selected ? const Icon(Icons.check) : null,
                    onTap: () =>
                        Navigator.pop(context, selected ? null : role.name),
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
