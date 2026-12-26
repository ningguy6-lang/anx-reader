import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/more_settings.dart';
import 'package:flutter/material.dart';

Widget widgetTitle(String title, ReadingSettings? settings) {
  Widget settingsButton = settings == null
      ? const SizedBox(height: 48)
      : SizedBox(
          height: 48,
          child: Builder(
            builder: (context) => IconButton(
              tooltip: MaterialLocalizations.of(context).moreButtonTooltip,
              onPressed: () => showMoreSettings(context, settings),
              icon: const ui.AnxLineIcon(ui.AnxGlyph.settings),
            ),
          ),
        );

  return Column(
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 28,
                fontFamily: Prefs().displayFont,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          settingsButton,
        ],
      ),
      const Divider(),
    ],
  );
}
