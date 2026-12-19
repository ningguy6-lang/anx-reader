import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/theme.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/reading_page.dart' show epubPlayerKey;
import 'package:anx_reader/widgets/reading_page/style_widget.dart';
import 'package:anx_reader/widgets/reading_page/widgets/bgimg_selector.dart';
import 'package:flutter/material.dart';

/// Reuse the reader's own controls without opening a book or a WebView.
class ReadingLayoutPage extends StatefulWidget {
  const ReadingLayoutPage({super.key});

  @override
  State<ReadingLayoutPage> createState() => _ReadingLayoutPageState();
}

class _ReadingLayoutPageState extends State<ReadingLayoutPage> {
  var _themes = themeDao.selectThemes();

  Future<void> _open(Widget child) async {
    if (!mounted) return;
    if (child is SizedBox) {
      Navigator.of(context).pop();
      return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => Scaffold(
          appBar: AppBar(
            title: Text(
              child is BgimgSelector
                  ? L10n.of(context).readingPageStyleBackground
                  : L10n.of(context).settingsAppearanceTheme,
            ),
          ),
          body: SingleChildScrollView(child: child),
        ),
      ),
    );
    if (mounted) setState(() => _themes = themeDao.selectThemes());
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.readingPageStyle)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          children: [
            SwitchListTile(
              title: Text(l.useBookStyles),
              subtitle: Text(l.useBookStylesDescription),
              value: Prefs().useBookStyles,
              onChanged: (value) =>
                  setState(() => Prefs().useBookStyles = value),
            ),
            const SizedBox(height: 16),
            FutureBuilder(
              future: _themes,
              builder: (context, snapshot) => StyleWidget(
                showTitle: false,
                themes: snapshot.data ?? const [],
                epubPlayerKey: epubPlayerKey,
                setCurrentPage: _open,
                hideAppBarAndBottomBar: () {},
              ),
            ),
          ],
        ),
      ),
    );
  }
}
