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
            icon: const Icon(Icons.brightness_auto),
          ),
          SegmentButtonItem(
            value: 'dark',
            label: L10n.of(context).settingsDarkMode,
            icon: const Icon(Icons.brightness_2),
          ),
          SegmentButtonItem(
            value: 'light',
            label: L10n.of(context).settingsLightMode,
            icon: const Icon(Icons.brightness_5),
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
