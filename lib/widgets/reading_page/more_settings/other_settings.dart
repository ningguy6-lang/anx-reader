import 'package:anx_reader/dao/theme.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader/utils/platform_utils.dart';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/page_turn_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/utils/ui/status_bar.dart';
import 'package:anx_reader/widgets/common/anx_segmented_button.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/page_turning/diagram.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/page_turning/page_turn_dropdown.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/page_turning/types_and_icons.dart';
import 'package:flutter/material.dart';

class OtherSettings extends StatefulWidget {
  const OtherSettings({super.key});

  @override
  State<OtherSettings> createState() => _OtherSettingsState();
}

class _OtherSettingsState extends State<OtherSettings> {
  @override
  Widget build(BuildContext context) {
    Widget screenTimeout() {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
          L10n.of(context).readingPageScreenTimeout,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        leadingAndTrailingTextStyle: TextStyle(
          fontSize: 16,
          color: Theme.of(context).textTheme.bodyLarge!.color,
        ),
        subtitle: Row(
          children: [
            Text(L10n.of(context).commonMinutes(Prefs().awakeTime)),
            Expanded(
              child: Slider(
                min: 0,
                max: 60,
                label: Prefs().awakeTime.toString(),
                value: Prefs().awakeTime.toDouble(),
                onChangeEnd: (value) => setState(() {
                  ReaderScope.of(context)?.page?.setAwakeTimer(value.toInt());
                }),
                onChanged: (value) => setState(() {
                  Prefs().awakeTime = value.toInt();
                }),
              ),
            ),
          ],
        ),
      );
    }

    ListTile fullScreen() {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        trailing: Switch(
          value: Prefs().hideStatusBar,
          onChanged: (bool? value) => setState(() {
            Prefs().saveHideStatusBar(value!);
            if (value) {
              hideStatusBar();
            } else {
              showStatusBar();
            }
          }),
        ),
        title: Text(L10n.of(context).readingPageFullScreen),
      );
    }

    Widget pageTurningControl() {
      int currentType = Prefs().pageTurningType;
      ScrollController scrollController = ScrollController();
      PageTurnMode currentMode = PageTurnMode.fromCode(Prefs().pageTurnMode);

      return StatefulBuilder(
        builder:
            (BuildContext context, void Function(void Function()) setState) {
              void onTap(int index) {
                setState(() {
                  Prefs().pageTurningType = index;
                  currentType = index;
                });
              }

              void onModeChanged(Set<PageTurnMode> selected) {
                setState(() {
                  currentMode = selected.first;
                  Prefs().pageTurnMode = selected.first.code;
                });
              }

              void onCustomConfigChanged(int index, PageTurningType type) {
                List<int> config = Prefs().customPageTurnConfig;
                config[index] = type.index;
                Prefs().customPageTurnConfig = config;
              }

              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      L10n.of(context).readingPagePageTurningMethod,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const Spacer(),
                    AnxSegmentedButton<PageTurnMode>(
                      segments: [
                        SegmentButtonItem(
                          value: PageTurnMode.simple,
                          label: L10n.of(context).pageTurnModeSimple,
                        ),
                        SegmentButtonItem(
                          value: PageTurnMode.custom,
                          label: L10n.of(context).pageTurnModeCustom,
                        ),
                      ],
                      selected: {currentMode},
                      onSelectionChanged: onModeChanged,
                    ),
                  ],
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 12),
                    if (currentMode == PageTurnMode.simple) ...[
                      SizedBox(
                        height: 120,
                        child: ListView.builder(
                          controller: scrollController,
                          itemCount: pageTurningTypes.length,
                          shrinkWrap: true,
                          scrollDirection: Axis.horizontal,
                          itemBuilder: (context, index) {
                            return Padding(
                              padding: const EdgeInsets.all(8.0),
                              child: Directionality(
                                textDirection:
                                    Prefs().pageTurnStyle.isRightToLeft
                                    ? TextDirection.rtl
                                    : TextDirection.ltr,
                                child: getPageTurningDiagram(
                                  context,
                                  pageTurningTypes[index],
                                  pageTurningIcons[index],
                                  currentType == index,
                                  () => onTap(index),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ] else ...[
                      Text(
                        L10n.of(context).customPageTurnConfig,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 8),
                      Column(
                        children: [
                          for (int row = 0; row < 3; row++)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8.0),
                              child: Row(
                                children: [
                                  for (int col = 0; col < 3; col++)
                                    Expanded(
                                      child: Padding(
                                        padding: EdgeInsets.only(
                                          right: col < 2 ? 8.0 : 0,
                                        ),
                                        child: Builder(
                                          builder: (context) {
                                            int index = row * 3 + col;
                                            List<int> config =
                                                Prefs().customPageTurnConfig;
                                            return PageTurnDropdown(
                                              value: PageTurningType
                                                  .values[config[index]],
                                              onChanged: (type) {
                                                if (type != null) {
                                                  setState(() {
                                                    onCustomConfigChanged(
                                                      index,
                                                      type,
                                                    );
                                                  });
                                                }
                                              },
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              );
            },
      );
    }

    Widget autoTranslateSelection() {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        trailing: Switch(
          value: Prefs().autoTranslateSelection,
          onChanged: (bool value) => setState(() {
            Prefs().autoTranslateSelection = value;
          }),
        ),
        title: Text(L10n.of(context).readingPageAutoTranslateSelection),
      );
    }

    Widget autoSummaryPreviousContent() {
      final delayLabels = [
        L10n.of(context).readingPageAutoSummaryDelayEveryTime,
        L10n.of(context).readingPageAutoSummaryDelay30Minutes,
        L10n.of(context).readingPageAutoSummaryDelay3Hours,
        L10n.of(context).readingPageAutoSummaryDelayNextDay,
        L10n.of(context).readingPageAutoSummaryDelay3Days,
        L10n.of(context).readingPageAutoSummaryDelay1Week,
      ];
      return Column(
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(L10n.of(context).readingPageAutoSummaryPreviousContent),
            trailing: Switch(
              value: Prefs().autoSummaryPreviousContent,
              onChanged: (bool value) => setState(() {
                Prefs().autoSummaryPreviousContent = value;
              }),
            ),
          ),
          if (Prefs().autoSummaryPreviousContent)
            Padding(
              padding: const EdgeInsets.only(left: 16.0),
              child: Column(
                children: [
                  Row(
                    children: [
                      SizedBox(
                        width: 56,
                        child: Text(
                          delayLabels[Prefs().autoSummaryDelayLevel],
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          min: 0,
                          max: 5,
                          divisions: 5,
                          value: Prefs().autoSummaryDelayLevel.toDouble(),
                          onChanged: (value) => setState(() {
                            Prefs().autoSummaryDelayLevel = value.toInt();
                          }),
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8.0),
                    child: Text(
                      L10n.of(context).readingPageAutoSummaryDelaySubtitle(
                        delayLabels[Prefs().autoSummaryDelayLevel],
                      ),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
    }

    Widget autoMarkSelection() {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        trailing: Switch(
          value: Prefs().autoMarkSelection,
          onChanged: (bool value) => setState(() {
            Prefs().autoMarkSelection = value;
          }),
        ),
        title: Text(L10n.of(context).readingPageAutoMarkSelection),
        subtitle: Text(L10n.of(context).readingPageAutoMarkSelectionTips),
      );
    }

    ListTile autoAdjustReadingTheme() {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(L10n.of(context).readingPageAutoAdjustReadingTheme),
        subtitle: Text(L10n.of(context).readingPageAutoAdjustReadingThemeTips),
        trailing: Switch(
          value: Prefs().autoAdjustReadingTheme,
          onChanged: (bool value) async {
            final player = ReaderScope.of(context)?.player;
            final themes = await themeDao.selectThemes();
            if (!mounted) return;
            setState(() => Prefs().autoAdjustReadingTheme = value);
            if (player?.mounted == true) {
              player?.changeTheme(Prefs().resolveTheme(themes));
            }
          },
        ),
      );
    }

    ListTile keyboardTurnPage() {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(L10n.of(context).readingPageVolumeKeyTurnPage),
        trailing: Switch(
          value: Prefs().volumeKeyTurnPage,
          onChanged: (bool value) => setState(() {
            Prefs().volumeKeyTurnPage = value;
          }),
        ),
      );
    }

    ListTile swapPageTurnArea() {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(L10n.of(context).readingPageSwapPageTurnArea),
        subtitle: Text(L10n.of(context).readingPageSwapPageTurnAreaTips),
        trailing: Switch(
          value: Prefs().swapPageTurnArea,
          onChanged: (bool value) => setState(() {
            Prefs().swapPageTurnArea = value;
          }),
        ),
      );
    }

    ListTile showMenuOnHover() {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(L10n.of(context).readingPageShowMenuOnHover),
        subtitle: Text(L10n.of(context).readingPageShowMenuOnHoverTips),
        trailing: Switch(
          value: Prefs().showMenuOnHover,
          onChanged: (bool value) => setState(() {
            Prefs().showMenuOnHover = value;
          }),
        ),
      );
    }

    ListTile keyboardShortcutTurnPage() {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(L10n.of(context).readingPageKeyboardShortcutTurnPage),
        subtitle: Text(
          L10n.of(context).readingPageKeyboardShortcutTurnPageTips,
        ),
        trailing: Switch(
          value: Prefs().keyboardShortcutTurnPage,
          onChanged: (bool value) => setState(() {
            Prefs().keyboardShortcutTurnPage = value;
          }),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(8.0),
      child: Column(
        children: [
          SwitchListTile(
            title: Text(L10n.of(context).turnTap),
            value: Prefs().tapTurnsPage,
            onChanged: (v) => setState(() => Prefs().tapTurnsPage = v),
          ),
          if (AnxPlatform.isDesktop)
            SwitchListTile(
              title: Text(L10n.of(context).turnWheel),
              value: Prefs().wheelTurnsPage,
              onChanged: (v) => setState(() => Prefs().wheelTurnsPage = v),
            ),
          SettingFocus.mark(
            context,
            L10n.of(context).readingPageFullScreen,
            fullScreen(),
          ),
          if (AnxPlatform.isAndroid)
            SettingFocus.mark(
              context,
              L10n.of(context).readingPageVolumeKeyTurnPage,
              keyboardTurnPage(),
            ),
          // if (PageTurnMode.fromCode(Prefs().pageTurnMode) ==
          //     PageTurnMode.simple)
          SettingFocus.mark(
            context,
            L10n.of(context).readingPageSwapPageTurnArea,
            swapPageTurnArea(),
          ),
          SettingFocus.mark(
            context,
            L10n.of(context).readingPageShowMenuOnHover,
            showMenuOnHover(),
          ),
          if (AnxPlatform.isDesktop)
            SettingFocus.mark(
              context,
              L10n.of(context).readingPageKeyboardShortcutTurnPage,
              keyboardShortcutTurnPage(),
            ),
          SettingFocus.mark(
            context,
            L10n.of(context).readingPageAutoAdjustReadingTheme,
            autoAdjustReadingTheme(),
          ),
          SettingFocus.mark(
            context,
            L10n.of(context).readingPageAutoTranslateSelection,
            autoTranslateSelection(),
          ),
          SettingFocus.mark(
            context,
            L10n.of(context).readingPageAutoMarkSelection,
            autoMarkSelection(),
          ),
          SettingFocus.mark(
            context,
            L10n.of(context).readingPageAutoSummaryPreviousContent,
            autoSummaryPreviousContent(),
          ),
          SettingFocus.mark(
            context,
            L10n.of(context).readingPageScreenTimeout,
            screenTimeout(),
          ),
          SettingFocus.mark(
            context,
            L10n.of(context).readingPagePageTurningMethod,
            pageTurningControl(),
          ),
        ],
      ),
    );
  }
}
