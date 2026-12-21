import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/tts_factory.dart';
import 'package:anx_reader/service/tts/tts_service.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:flutter/material.dart';

class TtsRoleControl extends StatelessWidget {
  const TtsRoleControl({super.key});

  Future<void> _choose(BuildContext context, TtsService service) async {
    final prefs = Prefs();
    final original = prefs.ttsRoleMode(service.name);
    var choice = original;
    final result = await showDialog<TtsRoleMode>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => ListenableBuilder(
          listenable: prefs,
          builder: (context, _) {
            final l = L10n.of(context);
            final assisted = choice == TtsRoleMode.assisted;
            final model = assisted ? ModelGateway.resolve() : null;
            final blocked =
                choice != TtsRoleMode.off &&
                (service.isOnline || assisted) &&
                !prefs.aiPrivacy.available(AiData.bookText, AiExtra.narration);
            final ready = !blocked && (!assisted || model?.canSend == true);
            Widget option(TtsRoleMode mode, String label, [String? hint]) =>
                RadioListTile<TtsRoleMode>(
                  key: ValueKey('role-${mode.name}'),
                  value: mode,
                  contentPadding: EdgeInsets.zero,
                  title: Text(label),
                  subtitle: hint == null ? null : Text(hint),
                );

            return AlertDialog(
              scrollable: true,
              title: Text(l.ttsRoles),
              content: SizedBox(
                width: 410,
                child: RadioGroup<TtsRoleMode>(
                  groupValue: choice,
                  onChanged: (value) {
                    if (value != null) setState(() => choice = value);
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        service.getLabel(context),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        l.ttsRoleQuestion,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      option(TtsRoleMode.off, l.codeHighlightOff),
                      option(
                        TtsRoleMode.direct,
                        l.ttsRoleDirect,
                        service.provider.supportsDialogue
                            ? l.ttsRoleNativeHint
                            : l.ttsRoleSwitchHint,
                      ),
                      if (EnvVar.enableAIFeature)
                        option(
                          TtsRoleMode.assisted,
                          l.ttsRoleAssisted,
                          '${l.ttsRoleModelHint} ${l.ttsAliasModel}',
                        ),
                      if (assisted)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.auto_awesome_outlined),
                          title: Text(
                            model == null
                                ? l.settingsAiProviders
                                : '${model.title} · ${model.model}',
                          ),
                          subtitle: model?.canSend == true
                              ? Text(Uri.parse(model!.url.trim()).origin)
                              : Text(l.settingsAiProviderNoValidKeys),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () async {
                            await Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => const AiProviderListPage(),
                              ),
                            );
                            if (context.mounted) setState(() {});
                          },
                        ),
                      if (blocked) const AiPrivacyNotice(AiData.bookText),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l.commonCancel),
                ),
                FilledButton(
                  onPressed: ready
                      ? () => Navigator.pop(context, choice)
                      : null,
                  child: Text(l.commonConfirm),
                ),
              ],
            );
          },
        ),
      ),
    );
    if (result == null ||
        result == original ||
        prefs.ttsService != service.name) {
      return;
    }
    if (await prefs.saveTtsRoleMode(service.name, result)) {
      if (prefs.ttsService == service.name) {
        await TtsFactory().current.changeRoles();
      }
    } else if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(L10n.of(context).commonError)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    return SettingFocus.mark(
      context,
      l.ttsRoles,
      ListenableBuilder(
        listenable: Prefs(),
        builder: (context, _) {
          final service = getTtsService(Prefs().ttsService);
          final mode = Prefs().ttsRoleMode(service.name);
          return ValueListenableBuilder(
            valueListenable: TtsFactory().current.analyzingRoles,
            builder: (context, analyzing, _) => TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 48),
                padding: const EdgeInsets.symmetric(horizontal: 20),
              ),
              onPressed: () => _choose(context, service),
              child: Row(
                children: [
                  const Icon(Icons.record_voice_over_outlined),
                  const SizedBox(width: 10),
                  Expanded(child: Text(l.ttsRoles)),
                  Flexible(
                    child: Text(
                      analyzing
                          ? l.ttsRoleAnalyzing
                          : switch (mode) {
                              TtsRoleMode.off => l.ttsStopAfter(0),
                              TtsRoleMode.direct => 'TTS',
                              TtsRoleMode.assisted => 'AI + TTS',
                            },
                    ),
                  ),
                  const Icon(Icons.chevron_right),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
