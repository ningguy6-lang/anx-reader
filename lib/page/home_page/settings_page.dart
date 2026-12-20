import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/iap_page.dart';
import 'package:anx_reader/page/settings_page/more_settings_page.dart';
import 'package:anx_reader/providers/iap.dart';
import 'package:anx_reader/service/iap/iap_service.dart';
import 'package:anx_reader/utils/env_var.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key, this.controller});
  final ScrollController? controller;
  @override
  Widget build(BuildContext context, WidgetRef ref) => SubMoreSettings(
    root: true,
    controller: controller,
    extras: [
      if (EnvVar.enableInAppPurchase)
        ListTile(
          title: Text(L10n.of(context).iapPageTitle),
          leading: const Icon(Icons.star_outline),
          subtitle: Text(
            ref
                .watch(iapProvider)
                .maybeWhen(
                  data: (state) => state.status.title(context),
                  orElse: () => L10n.of(context).iapStatusUnknown,
                ),
          ),
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (context) => const IAPPage()),
            );
          },
        ),
    ],
  );
}
