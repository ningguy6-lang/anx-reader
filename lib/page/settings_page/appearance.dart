import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:anx_reader/widgets/common/reader_slider.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/font_model.dart';
import 'package:anx_reader/page/settings_page/subpage/font_manager.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/widgets/settings/settings_title.dart';
import 'package:anx_reader/widgets/common/reader_dialog.dart';
import 'package:anx_reader/widgets/settings/theme_mode.dart';
import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:provider/provider.dart';
import 'package:anx_reader/widgets/settings/settings_section.dart';
import 'package:anx_reader/widgets/settings/settings_tile.dart';

const List<Map<String, String>> languageOptions = [
  {'system': 'System'},
  {'English': 'en'},
  {'简体中文': 'zh-CN'},
  {'繁體中文': 'zh-TW'},
  {'文言文': 'zh-LZH'},
  {'Türkçe': 'tr'},
  {'Deutsch': 'de'},
  {'العربية': 'ar'},
  {'Русский': 'ru'},
  {'Français': 'fr'},
  {'Español': 'es'},
  {'Italiano': 'it'},
  {'Português': 'pt'},
  {'日本語': 'ja'},
  {'한국어': 'ko'},
  {'Română': 'ro'},
];

class AppearanceSetting extends StatefulWidget {
  const AppearanceSetting({super.key});

  @override
  State<AppearanceSetting> createState() => _AppearanceSettingState();
}

class _AppearanceSettingState extends State<AppearanceSetting> {
  @override
  Widget build(BuildContext context) {
    // The navigator keeps this route alive when MaterialApp rebuilds.
    // Subscribe here as well so controlled settings never use stale values.
    return ListenableBuilder(
      listenable: Prefs(),
      builder: (context, _) => _buildSettings(context),
    );
  }

  Widget _buildSettings(BuildContext context) {
    final tag = Prefs().locale?.toLanguageTag();
    final languageSubtitle =
        languageOptions
            .where((option) => option.values.first == tag)
            .firstOrNull
            ?.keys
            .first ??
        L10n.of(context).settingsSystemMode;

    return settingsSections(
      sections: [
        SettingsSection(
          title: Text(L10n.of(context).settingsAppearanceTheme),
          tiles: [
            const CustomSettingsTile(
              child: Padding(
                padding: EdgeInsets.fromLTRB(20, 8, 20, 8),
                child: ChangeThemeMode(),
              ),
            ),
            SettingsTile.navigation(
              title: Text(L10n.of(context).settingsAppearanceThemeColor),
              leading: const ui.AnxLineIcon(ui.AnxGlyph.palette),
              onPressed: (context) async {
                await showColorPickerDialog(context);
              },
            ),
            SettingsTile.switchTile(
              title: const Text("OLED Dark Mode"),
              leading: const ui.AnxLineIcon(ui.AnxGlyph.moon),
              initialValue: Prefs().trueDarkMode,
              onToggle: (bool value) {
                setState(() {
                  Prefs().trueDarkMode = value;
                });
              },
            ),
          ],
        ),
        SettingsSection(
          title: Text(L10n.of(context).componentAppearance),
          tiles: [
            SettingsTile.switchTile(
              key: const ValueKey('component-high-material'),
              title: Text(L10n.of(context).componentHighMaterial),
              leading: const ui.AnxLineIcon(ui.AnxGlyph.spark),
              description: Text(
                L10n.of(context).componentHighMaterialDescription,
              ),
              initialValue: Prefs().componentHighMaterial && !Prefs().eInkMode,
              enabled: !Prefs().eInkMode,
              onToggle: (value) => Prefs().componentHighMaterial = value,
            ),
            SettingsTile.switchTile(
              key: const ValueKey('component-eink'),
              title: Text(L10n.of(context).eInkMode),
              leading: const Icon(Icons.contrast),
              description: Text(L10n.of(context).componentInkDescription),
              initialValue: Prefs().eInkMode,
              onToggle: (value) => Prefs().eInkMode = value,
            ),
            SettingsTile.switchTile(
              key: const ValueKey('component-motion'),
              title: Text(L10n.of(context).componentMotion),
              leading: const ui.AnxLineIcon(ui.AnxGlyph.animation),
              initialValue:
                  Prefs().componentMotion &&
                  !Prefs().eInkMode &&
                  !MediaQuery.disableAnimationsOf(context),
              enabled:
                  !Prefs().eInkMode && !MediaQuery.disableAnimationsOf(context),
              onToggle: (value) => Prefs().componentMotion = value,
            ),
            CustomSettingsTile(
              child: SettingFocus.mark(
                context,
                L10n.of(context).componentRadius,
                ListTile(
                  title: Text(L10n.of(context).componentRadius),
                  subtitle: ReaderSlider(
                    key: const ValueKey('component-radius-slider'),
                    label: L10n.of(context).componentRadius,
                    value: Prefs().componentRadius,
                    min: 0,
                    max: 32,
                    divisions: 32,
                    format: (value) => '${value.round()} px',
                    // Preview the thumb locally; only rebuild the global
                    // theme once the pointer is released or a step is chosen.
                    onChangeEnd: (value) => Prefs().componentRadius = value,
                  ),
                ),
              ),
            ),
            CustomSettingsTile(
              child: SettingFocus.mark(
                context,
                L10n.of(context).componentIconStrokeWidth,
                ListTile(
                  title: Text(L10n.of(context).componentIconStrokeWidth),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ReaderSlider(
                        key: const ValueKey('component-icon-stroke-slider'),
                        label: L10n.of(context).componentIconStrokeWidth,
                        value: Prefs().componentIconStrokeWidth,
                        min: ui.AnxIconStrokeTheme.minWidth,
                        max: ui.AnxIconStrokeTheme.maxWidth,
                        divisions: ui.AnxIconStrokeTheme.divisions,
                        format: (value) => value.toStringAsFixed(2),
                        onChanged: (value) =>
                            Prefs().componentIconStrokeWidth = value,
                      ),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        alignment: WrapAlignment.spaceBetween,
                        spacing: 12,
                        runSpacing: 8,
                        children: [
                          const Row(
                            key: ValueKey('component-icon-stroke-preview'),
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ui.AnxLineIcon(ui.AnxGlyph.book),
                              SizedBox(width: 12),
                              ui.AnxLineIcon(ui.AnxGlyph.bookmark),
                              SizedBox(width: 12),
                              ui.AnxLineIcon(ui.AnxGlyph.headphones),
                              SizedBox(width: 12),
                              ui.AnxLineIcon(ui.AnxGlyph.settings),
                            ],
                          ),
                          ReaderComponentTheme.ensure(
                            context,
                            ui.AnxButton(
                              key: const ValueKey(
                                'component-icon-stroke-reset',
                              ),
                              label: L10n.of(context).commonReset,
                              glyph: ui.AnxGlyph.restore,
                              style: ui.AnxButtonStyle.secondary,
                              onTap:
                                  Prefs().componentIconStrokeWidth ==
                                      ui.AnxIconStrokeTheme.defaultWidth
                                  ? null
                                  : () => Prefs().componentIconStrokeWidth =
                                        ui.AnxIconStrokeTheme.defaultWidth,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        SettingsSection(
          title: Text(L10n.of(context).settingsAppearanceDisplay),
          tiles: [
            SettingsTile.navigation(
              title: Text(L10n.of(context).manageReaderFonts),
              leading: const ui.AnxLineIcon(ui.AnxGlyph.heading),
              value: Text(
                Prefs().appFont?.label ?? L10n.of(context).systemFont,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onPressed: (context) async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        const FontManagerPage(initialScope: FontScope.app),
                  ),
                );
                if (mounted) setState(() {});
              },
            ),
            SettingsTile.navigation(
              title: Text(L10n.of(context).settingsAppearanceLanguage),
              value: Text(languageSubtitle),
              leading: const ui.AnxLineIcon(ui.AnxGlyph.globe),
              onPressed: (context) {
                showLanguagePickerDialog(context);
              },
            ),
            SettingsTile.switchTile(
              title: Text(L10n.of(context).settingsAppearanceOpenBookAnimation),
              leading: const ui.AnxLineIcon(ui.AnxGlyph.animation),
              initialValue:
                  Prefs().animateBooks &&
                  !MediaQuery.disableAnimationsOf(context),
              enabled:
                  Prefs().componentMotion &&
                  !Prefs().eInkMode &&
                  !MediaQuery.disableAnimationsOf(context),
              onToggle: (bool value) {
                setState(() {
                  Prefs().openBookAnimation = value;
                });
              },
            ),
            SettingsTile.switchTile(
              title: Text(L10n.of(context).settingsAdvancedAutoHideBottomBar),
              leading: const ui.AnxLineIcon(ui.AnxGlyph.jumpBottom),
              initialValue: Prefs().autoHideBottomBar,
              onToggle: (value) {
                Prefs().autoHideBottomBar = value;
                setState(() {});
              },
            ),
            SettingsTile.switchTile(
              title: Text(L10n.of(context).reduceVibrationFeedback),
              leading: const ui.AnxLineIcon(ui.AnxGlyph.vibration),
              initialValue: Prefs().reduceVibrationFeedback,
              onToggle: (bool value) {
                setState(() {
                  Prefs().reduceVibrationFeedback = value;
                });
              },
            ),
            SettingsTile.switchTile(
              title: Text(L10n.of(context).readingPageShowActionLabels),
              leading: const ui.AnxLineIcon(ui.AnxGlyph.subtitles),
              initialValue: Prefs().showActionLabels,
              onToggle: (bool value) {
                setState(() {
                  Prefs().showActionLabels = value;
                });
              },
              description: Text(
                L10n.of(context).readingPageShowActionLabelsTips,
              ),
            ),
          ],
        ),
        SettingsSection(
          title: Text(L10n.of(context).settingsBookshelfCover),
          tiles: [
            CustomSettingsTile(
              child: SettingFocus.mark(
                context,
                L10n.of(context).settingsBookshelfCoverWidth,
                ListTile(
                  title: Text(L10n.of(context).settingsBookshelfCoverWidth),
                  subtitle: Row(
                    children: [
                      Text(Prefs().bookCoverWidth.toStringAsFixed(0)),
                      Expanded(
                        child: Slider(
                          value: Prefs().bookCoverWidth,
                          onChanged: (value) {
                            setState(() {
                              Prefs().bookCoverWidth = value;
                            });
                          },
                          max: 260,
                          min: 80,
                          divisions: 18,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SettingsTile.switchTile(
              title: Text(
                L10n.of(context).settingsBookshelfDefaultCoverShowTitle,
              ),
              leading: const Icon(Icons.title),
              initialValue: Prefs().showBookTitleOnDefaultCover,
              onToggle: (bool value) {
                setState(() {
                  Prefs().showBookTitleOnDefaultCover = value;
                });
              },
            ),
            SettingsTile.switchTile(
              title: Text(
                L10n.of(context).settingsBookshelfDefaultCoverShowAuthor,
              ),
              leading: const Icon(Icons.person),
              initialValue: Prefs().showAuthorOnDefaultCover,
              onToggle: (bool value) {
                setState(() {
                  Prefs().showAuthorOnDefaultCover = value;
                });
              },
            ),
            // SettingsTile.switchTile(
            //   title: Text(
            //       L10n.of(context).settingsAdvancedUseOriginalCoverRatio),
            //   leading: const Icon(Icons.photo_size_select_large_outlined),
            //   initialValue: Prefs().useOriginalCoverRatio,
            //   onToggle: (bool value) {
            //     setState(() {
            //       Prefs().useOriginalCoverRatio = value;
            //     });
            //   },
            // ),
          ],
        ),
        SettingsSection(
          title: Text(L10n.of(context).settingsAppearanceBottomNavigatorShow),
          tiles: [
            if (EnvVar.enableAIFeature)
              SettingsTile.switchTile(
                title: Text(L10n.of(context).navBarAI),
                initialValue: Prefs().bottomNavigatorShowAI,
                onToggle: (bool value) {
                  setState(() {
                    Prefs().bottomNavigatorShowAI = value;
                  });
                },
              ),
            SettingsTile.switchTile(
              title: Text(L10n.of(context).navBarStatistics),
              initialValue: Prefs().bottomNavigatorShowStatistics,
              onToggle: (bool value) {
                setState(() {
                  Prefs().bottomNavigatorShowStatistics = value;
                });
              },
            ),
            SettingsTile.switchTile(
              title: Text(L10n.of(context).navBarNotes),
              initialValue: Prefs().bottomNavigatorShowNote,
              onToggle: (bool value) {
                setState(() {
                  Prefs().bottomNavigatorShowNote = value;
                });
              },
            ),
          ],
        ),
      ],
    );
  }
}

Future<void> showLanguagePickerDialog(BuildContext context) async {
  final l10n = L10n.of(context);
  final current = Prefs().locale?.toLanguageTag() ?? 'System';
  final choice = await showReaderDialog<String>(
    context: context,
    builder: (context) => ReaderDialog.options(
      title: Text(l10n.settingsAppearanceLanguage),
      actions: [
        ReaderDialogAction(
          label: l10n.commonCancel,
          onPressed: () => Navigator.pop(context),
        ),
      ],
      children: [
        for (final option in languageOptions)
          ui.AnxChoiceRow(
            label: option.values.first == 'System'
                ? l10n.settingsSystemMode
                : option.keys.first,
            radio: true,
            wrapLabel: true,
            selected: current == option.values.first,
            onTap: () => Navigator.pop(context, option.values.first),
          ),
      ],
    ),
  );
  if (choice != null && choice != current) {
    await Prefs().saveLocaleToPrefs(choice);
  }
}

Future<void> showColorPickerDialog(BuildContext context) async {
  final prefsProvider = Provider.of<Prefs>(context, listen: false);
  final currentColor = prefsProvider.themeColor;

  Color pickedColor = currentColor;

  await showReaderDialog<void>(
    context: context,
    builder: (BuildContext context) {
      return ReaderDialog(
        title: Text(L10n.of(context).settingsAppearanceThemeColor),
        content: SingleChildScrollView(
          child: ColorPicker(
            portraitOnly: true,
            pickerColor: pickedColor,
            onColorChanged: (color) {
              pickedColor = color;
            },
            enableAlpha: false,
            displayThumbColor: true,
            pickerAreaHeightPercent: 0.8,
          ),
        ),
        actions: <Widget>[
          ReaderDialogAction(
            label: L10n.of(context).commonCancel,
            onPressed: () {
              Navigator.of(context).pop();
            },
          ),
          ReaderDialogAction(
            primary: true,
            label: L10n.of(context).commonOk,
            onPressed: () {
              prefsProvider.saveThemeToPrefs(pickedColor.toARGB32());
              Navigator.of(context).pop();
            },
          ),
        ],
      );
    },
  );
}
