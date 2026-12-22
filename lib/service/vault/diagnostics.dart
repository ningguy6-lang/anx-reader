import 'dart:io';

import 'package:flutter/services.dart';

import '../../utils/log/common.dart';

// No URLs, response bodies, keys, exception strings or library identifiers.
enum SyncStage {
  start,
  snapshot,
  probe,
  directory,
  catalog,
  upload,
  verify,
  merge,
  complete,
  probeCreate,
  probePut,
  probeRead,
  probeList,
  probeCondition,
  readMismatch,
  missingEntry,
  invalidListing,
  checkFailed,
  unlockFailed,
  historyFailed,
  timeout,
  tls,
  connection,
  localFiles,
  probeCleanup,
  createRoot,
  listRoot,
  verifyLibraryKey,
  openCredential,
  openJournal,
  openHead,
  openBranch,
  invalidRecord,
  readHead,
  writeHead,
  readBranch,
  writeBranch,
  putObject,
  getObject,
  redirect,
  auth,
  retry,
  transport,
  failed,
}

class SyncDiagnostics {
  static const _channel = MethodChannel('anx/sync-diagnostics');
  static void record(SyncStage stage, [int status = 0]) {
    if (status < 0 || status > 599) return;
    AnxLog.info('Vault ${stage.name} $status');
    if (Platform.isMacOS) _native(stage, status);
  }

  static Future<void> _native(SyncStage stage, int status) async {
    try {
      await _channel.invokeMethod<void>('step', {
        'step': stage.name,
        'status': status,
      });
    } catch (_) {
      // Tests and non-hosted engines have no platform logger.
    }
  }
}
