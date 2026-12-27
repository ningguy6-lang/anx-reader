import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book_style.dart';
import 'package:anx_reader/widgets/common/anx_segmented_button.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:flutter/widgets.dart';

class TypographySelector extends StatelessWidget {
  const TypographySelector({super.key, required this.onChanged});

  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    return SettingFocus.mark(
      context,
      l.readingTypography,
      Semantics(
        label: l.readingTypography,
        container: true,
        child: AnxSegmentedButton<ReadingTypography>(
          showSelectedIcon: false,
          selected: {Prefs().readingTypography},
          segments: [
            SegmentButtonItem(
              value: ReadingTypography.chinese,
              label: l.typographyChinese,
            ),
            SegmentButtonItem(
              value: ReadingTypography.original,
              label: l.typographyOriginal,
            ),
            SegmentButtonItem(
              value: ReadingTypography.custom,
              label: l.pageTurnModeCustom,
            ),
          ],
          onSelectionChanged: (selection) {
            Prefs().readingTypography = selection.single;
            onChanged();
          },
        ),
      ),
    );
  }
}
