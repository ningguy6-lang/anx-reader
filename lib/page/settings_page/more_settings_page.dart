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
      leading: const Icon(Icons.settings_outlined),
      title: Text(L10n.of(context).settingsMoreSettings),
      trailing: const Icon(Icons.chevron_right),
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
  const SubMoreSettings({super.key});

  @override
  State<SubMoreSettings> createState() => _SubMoreSettingsState();
}

class _SubMoreSettingsState extends State<SubMoreSettings> {
  int selectedIndex = 0;
  Widget? settingsDetail;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([Prefs(), VaultSession.device]),
      builder: (context, _) {
        final showDeveloperEntry = Prefs().developerOptionsEnabled;
        return Scaffold(
          appBar: AppBar(
            leading: IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () {
                Navigator.pop(context);
              },
            ),
            title: Text(L10n.of(context).settingsMoreSettings),
          ),
          body: LayoutBuilder(
            builder: (context, constraints) {
              final l = L10n.of(context);
              final settings = SettingsArea.available.toList();

              settingsDetail ??= SettingsPageBody(
                isMobile: false,
                title: settings[0].title(l),
                sections: settings[0].page,
              );

              void setDetail(Widget detail, int id) {
                setState(() {
                  settingsDetail = detail;
                  selectedIndex = id;
                });
              }

              Widget settingsList(bool isMobile, bool showDeveloper) {
                final children = <Widget>[
                  for (int index = 0; index < settings.length; index++)
                    SettingsPageBuilder(
                      isMobile: isMobile,
                      id: index,
                      selectedIndex: selectedIndex,
                      setDetail: setDetail,
                      icon: Icon(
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
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        Navigator.push(
                          context,
                          CupertinoPageRoute(
                            builder: (context) => const DeveloperOptionsPage(),
                          ),
                        );
                      },
                    ),
                  const About(leadingColor: true),
                ];

                return ListView(children: children);
              }

              if (constraints.maxWidth > 600) {
                return Row(
                  children: [
                    Expanded(
                      flex: 1,
                      child: settingsList(false, showDeveloperEntry),
                    ),
                    const VerticalDivider(thickness: 1, width: 1),
                    Expanded(flex: 2, child: settingsDetail!),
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
