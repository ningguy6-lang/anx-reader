import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/tts_handler.dart';
import 'package:anx_reader/service/tts/tts_service.dart' as tts_svc;
import 'package:anx_reader/widgets/reading_page/tts_sleep_timer_control.dart';
import 'package:anx_reader/widgets/reading_page/tts_role_control.dart';
import 'package:anx_reader/widgets/reading_page/tts_role_manager.dart';
import 'package:anx_reader/widgets/reading_page/tts_speaker_control.dart';
import 'package:anx_reader/widgets/reading_page/widget_title.dart';
import 'package:anx_reader/page/book_player/epub_player.dart';
import 'package:anx_reader/page/settings_page/narrate.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/more_settings.dart';
import 'package:flutter/material.dart';
import 'package:iconsx_plus/iconsx_plus.dart';

class TtsWidget extends StatefulWidget {
  const TtsWidget({super.key, required this.epubPlayerKey});

  final GlobalKey<EpubPlayerState> epubPlayerKey;

  @override
  State<TtsWidget> createState() => _TtsWidgetState();
}

class _TtsWidgetState extends State<TtsWidget> {
  String _getTtsServiceLabel(BuildContext context) {
    final serviceId = Prefs().ttsService;
    if (serviceId == 'system') {
      return L10n.of(context).ttsTypeSystem;
    }
    return tts_svc.getTtsService(serviceId).getLabel(context);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TtsStateEnum>(
      valueListenable: TtsHandler().ttsStateNotifier,
      builder: (context, ttsState, child) {
        Widget volume() {
          return Row(
            children: [
              Text(L10n.of(context).ttsVolume),
              Expanded(
                child: Slider(
                  value: TtsHandler().volume,
                  onChanged: (newVolume) {
                    setState(() {
                      TtsHandler().volume = newVolume;
                    });
                  },
                  min: 0.0,
                  max: 1.0,
                  divisions: 10,
                  label: TtsHandler().volume.toStringAsFixed(1),
                ),
              ),
            ],
          );
        }

        Widget pitch() {
          return Row(
            children: [
              Text(L10n.of(context).ttsPitch),
              Expanded(
                child: Slider(
                  value: TtsHandler().pitch,
                  onChanged: (newPitch) {
                    setState(() {
                      TtsHandler().pitch = newPitch;
                    });
                  },
                  min: 0.5,
                  max: 2.0,
                  divisions: 15,
                  label: TtsHandler().pitch.toStringAsFixed(1),
                ),
              ),
            ],
          );
        }

        Widget rate() {
          return Row(
            children: [
              Text(L10n.of(context).ttsRate),
              Expanded(
                child: Slider(
                  value: TtsHandler().rate,
                  onChanged: (newRate) {
                    setState(() {
                      TtsHandler().rate = newRate;
                    });
                  },
                  min: 0.0,
                  max: 2.0,
                  divisions: 10,
                  label: TtsHandler().rate.toStringAsFixed(1),
                ),
              ),
            ],
          );
        }

        Widget sliders() {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 5, 20, 0),
            child: Column(
              children: [
                volume(),
                pitch(),
                rate(),
                Row(
                  children: [
                    Text(L10n.of(context).ttsType),
                    const Spacer(),
                    GestureDetector(
                      onTap: () {
                        showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          builder: (context) {
                            return FractionallySizedBox(
                              heightFactor: 0.7,
                              child: Padding(
                                padding: const EdgeInsets.only(top: 16.0),
                                child: const NarrateSettings(),
                              ),
                            );
                          },
                        ).then((_) {
                          // Refresh state if needed when sheet closes
                          setState(() {});
                        });
                      },
                      child: Row(
                        children: [
                          Text(
                            _getTtsServiceLabel(context),
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.primary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.arrow_forward_ios,
                            size: 14,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        }

        Widget buttons() {
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              IconButton(
                onPressed: () async {
                  final player = widget.epubPlayerKey.currentState;
                  if (player != null) {
                    await TtsHandler().playSection(player.ttsPrevSection);
                  }
                },
                icon: const Icon(EvaIcons.arrowhead_left),
              ),
              IconButton(
                onPressed: () {
                  TtsHandler().playPrevious();
                },
                icon: const Icon(EvaIcons.chevron_left),
              ),
              IconButton(
                onPressed: () async {
                  ttsState == TtsStateEnum.playing
                      ? audioHandler.pause()
                      : audioHandler.play();
                },
                icon: ttsState == TtsStateEnum.playing
                    ? const Icon(EvaIcons.pause_circle_outline)
                    : const Icon(EvaIcons.play_circle_outline),
              ),
              IconButton(
                onPressed: () {
                  audioHandler.stop();
                },
                icon: const Icon(EvaIcons.stop_circle_outline),
              ),
              IconButton(
                onPressed: () {
                  TtsHandler().playNext();
                },
                icon: const Icon(EvaIcons.chevron_right),
              ),
              IconButton(
                onPressed: () async {
                  final player = widget.epubPlayerKey.currentState;
                  if (player != null) {
                    await TtsHandler().playSection(player.ttsNextSection);
                  }
                },
                icon: const Icon(EvaIcons.arrowhead_right),
              ),
            ],
          );
        }

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 16.0),
          child: Column(
            children: [
              widgetTitle(L10n.of(context).ttsNarrator, ReadingSettings.style),
              buttons(),
              const Divider(),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      TtsSpeakerControl(handler: TtsHandler()),
                      TtsSleepTimerControl(timer: TtsHandler().sleepTimer),
                      const TtsRoleControl(),
                      if (widget.epubPlayerKey.currentState?.widget.book
                          case final book?)
                        TtsRoleManagerButton(book: book),
                      sliders(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
