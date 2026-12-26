import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/utils/theme_mode_to_string.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/widgets/common/anx_segmented_button.dart';
import 'package:flutter/material.dart';

class ChangeThemeMode extends StatelessWidget {
  const ChangeThemeMode({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Prefs(),
      builder: (context, _) => AnxSegmentedButton<String>(
        segments: <SegmentButtonItem<String>>[
          SegmentButtonItem(
            value: 'auto',
            label: L10n.of(context).settingsSystemMode,
            icon: const ui.AnxLineIcon(ui.AnxGlyph.autoLight),
          ),
          SegmentButtonItem(
            value: 'dark',
            label: L10n.of(context).settingsDarkMode,
            icon: const ui.AnxLineIcon(ui.AnxGlyph.moon),
          ),
          SegmentButtonItem(
            value: 'light',
            label: L10n.of(context).settingsLightMode,
            icon: const ui.AnxLineIcon(ui.AnxGlyph.sun),
          ),
        ],
        selected: {themeModeToString(Prefs().themeMode)},
        onSelectionChanged: (Set<String> newSelection) {
          final String mode = newSelection.first;
          Prefs().saveThemeModeToPrefs(mode);
        },
      ),
    );
  }
}
