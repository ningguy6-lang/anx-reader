import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/reading_layout.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/other_settings.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/reading_settings.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/style_settings.dart';
import 'package:anx_reader/widgets/settings/settings_section.dart';
import 'package:anx_reader/widgets/settings/settings_tile.dart';
import 'package:anx_reader/widgets/settings/settings_title.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class ReadingSettings extends ConsumerStatefulWidget {
  const ReadingSettings({super.key});

  @override
  ConsumerState<ReadingSettings> createState() => _ReadingSettingsState();
}

class _ReadingSettingsState extends ConsumerState<ReadingSettings> {
  @override
  Widget build(BuildContext context) {
    return settingsSections(
      sections: [
        SettingsSection(
          title: Text(L10n.of(context).readingPageReading),
          tiles: [CustomSettingsTile(child: ReadingMoreSettings())],
        ),
        SettingsSection(
          title: Text(L10n.of(context).readingPageStyle),
          tiles: [
            SettingsTile.navigation(
              title: Text(
                '${L10n.of(context).readingPageFontSize} · ${L10n.of(context).pageTurningStyle} · ${L10n.of(context).settingsAppearanceTheme}',
              ),
              leading: const Icon(Icons.format_size),
              onPressed: (context) => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ReadingLayoutPage()),
              ),
            ),
            CustomSettingsTile(child: StyleSettings()),
          ],
        ),
        SettingsSection(
          title: Text(L10n.of(context).readingPageOther),
          tiles: [CustomSettingsTile(child: OtherSettings())],
        ),
      ],
    );
  }
}
