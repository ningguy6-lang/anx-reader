import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/more_settings.dart';
import 'package:flutter/material.dart';

Widget widgetTitle(String title, ReadingSettings? settings) {
  Widget settingsButton = settings == null
      ? const SizedBox(
          height: 48,
        )
      : SizedBox(
          height: 48,
          child: IconButton(
              onPressed: () => showMoreSettings(settings),
              icon: const Icon(Icons.settings)),
        );

  return Column(
    children: [
      Row(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 28,
              fontFamily: Prefs().displayFont,
              fontWeight: FontWeight.bold,
            ),
          ),
          const Spacer(),
          settingsButton,
        ],
      ),
      const Divider(),
    ],
  );
}
