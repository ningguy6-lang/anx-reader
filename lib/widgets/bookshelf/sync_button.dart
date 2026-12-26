import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/widgets/bookshelf/sync_status_bottom_sheet.dart';
import 'package:flutter/material.dart';

class SyncButton extends StatelessWidget {
  const SyncButton({super.key, this.session});
  final VaultSession? session;

  @override
  Widget build(BuildContext context) {
    final vault = session ?? VaultSession.device;
    return ListenableBuilder(
      listenable: vault,
      builder: (context, _) => IconButton(
        tooltip: '加密同步',
        icon: vault.busy
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const ui.AnxLineIcon(ui.AnxGlyph.sync),
        onPressed: () => showSyncStatusBottomSheet(context, session: vault),
      ),
    );
  }
}
