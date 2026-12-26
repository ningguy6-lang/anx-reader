import 'package:anx_reader_ui/anx_ui.dart' as ui;

import '../../widgets/settings/theme_mode.dart';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/developer/developer_options_page.dart';
import 'package:anx_reader/page/settings_page/settings_area.dart';
import 'package:anx_reader/page/settings_page/settings_page.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/widgets/settings/about.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

class MoreSettings extends StatelessWidget {
  const MoreSettings({super.key});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const ui.AnxLineIcon(ui.AnxGlyph.settings),
      title: Text(L10n.of(context).settingsMoreSettings),
      trailing: ui.AnxLineIcon(
        Directionality.of(context) == TextDirection.rtl
            ? ui.AnxGlyph.left
            : ui.AnxGlyph.right,
      ),
      onTap: () {
        Navigator.push(
          context,
          CupertinoPageRoute(
            fullscreenDialog: false,
            builder: (context) => const SubMoreSettings(),
          ),
        );
      },
    );
  }
}

class SubMoreSettings extends StatefulWidget {
  const SubMoreSettings({
    super.key,
    this.root = false,
    this.controller,
    this.extras = const [],
  });
  final bool root;
  final ScrollController? controller;
  final List<Widget> extras;

  @override
  State<SubMoreSettings> createState() => _SubMoreSettingsState();
}

class _SubMoreSettingsState extends State<SubMoreSettings> {
  int selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([Prefs(), VaultSession.device]),
      builder: (context, _) {
        final showDeveloperEntry = Prefs().developerOptionsEnabled;
        return Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            leading: widget.root
                ? null
                : IconButton(
                    tooltip: MaterialLocalizations.of(context)
                        .backButtonTooltip,
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const ui.AnxLineIcon(ui.AnxGlyph.back),
                  ),
            title: Text(
              widget.root
                  ? L10n.of(context).navBarSettings
                  : L10n.of(context).settingsMoreSettings,
            ),
          ),
          body: LayoutBuilder(
            builder: (context, constraints) {
              final l = L10n.of(context);
              final settings = SettingsArea.available.toList();

              final selected =
                  settings[selectedIndex.clamp(0, settings.length - 1)];
              void setDetail(Widget _, int id) =>
                  setState(() => selectedIndex = id);

              Widget settingsList(bool isMobile, bool showDeveloper) {
                final children = <Widget>[
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: ChangeThemeMode(),
                  ),
                  for (int index = 0; index < settings.length; index++)
                    SettingsPageBuilder(
                      isMobile: isMobile,
                      id: index,
                      selectedIndex: selectedIndex,
                      setDetail: setDetail,
                      icon: ui.AnxLineIcon(
                        settings[index].icon,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      title: settings[index].title(l),
                      sections: settings[index].page,
                      subTitles: settings[index].subtitles(l),
                    ),
                  if (showDeveloper)
                    ListTile(
                      leading: Icon(
                        Icons.developer_mode,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      title: const Text('Developer Options'),
                      trailing: ui.AnxLineIcon(
                        Directionality.of(context) == TextDirection.rtl
                            ? ui.AnxGlyph.left
                            : ui.AnxGlyph.right,
                      ),
                      onTap: () {
                        Navigator.push(
                          context,
                          CupertinoPageRoute(
                            builder: (context) => const DeveloperOptionsPage(),
                          ),
                        );
                      },
                    ),
                  ...widget.extras,
                  const About(leadingColor: true),
                ];

                return ListView(
                  controller: widget.controller,
                  padding: const EdgeInsets.only(bottom: 96),
                  children: children,
                );
              }

              if (constraints.maxWidth > 600) {
                return Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: settingsList(false, showDeveloperEntry),
                    ),
                    const VerticalDivider(thickness: 1, width: 1),
                    Expanded(
                      flex: 3,
                      child: KeyedSubtree(
                        key: ValueKey(selected),
                        child: SettingsPageBody(
                          isMobile: false,
                          title: selected.title(l),
                          sections: selected.page,
                        ),
                      ),
                    ),
                  ],
                );
              } else {
                return settingsList(true, showDeveloperEntry);
              }
            },
          ),
        );
      },
    );
  }
}
