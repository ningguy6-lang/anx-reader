import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class DeviceStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> delete();
}

/// One active account, stored as one record to avoid mixing credentials across
/// partial updates. No preferences or file fallback when the keyring is locked.
class SystemDeviceStore implements DeviceStore {
  const SystemDeviceStore()
    : _name = 'anx.vault.device.v1',
      _channel = const MethodChannel('anx/vault-device');

  const SystemDeviceStore.voice()
    : _name = 'anx.voice.device.v1',
      _channel = const MethodChannel('anx/voice-device');

  const SystemDeviceStore.localHistory()
    : _name = 'anx.history.device.v1',
      _channel = const MethodChannel('anx/history-device');

  const SystemDeviceStore.ai()
    : _name = 'anx.ai.device.v1',
      _channel = const MethodChannel('anx/ai-device');

  SystemDeviceStore.tts(String service)
    : _name = 'anx.tts-$service.device.v1',
      _channel = MethodChannel('anx/tts-$service-device');

  const SystemDeviceStore.conversion()
    : _name = 'anx.conversion.device.v1',
      _channel = const MethodChannel('anx/conversion-device');

  final String _name;
  final MethodChannel _channel;
  FlutterSecureStorage get _storage => FlutterSecureStorage(
    iOptions: IOSOptions(
      accountName: _name,
      accessibility: KeychainAccessibility.unlocked_this_device,
      synchronizable: false,
    ),
    wOptions: const WindowsOptions(useBackwardCompatibility: false),
  );

  // Android's plugin backend uses preferences. The native bridge uses Keystore
  // and noBackupFilesDir instead. Local Mac builds use hardware-bound Keychain.
  bool get _native => Platform.isAndroid || Platform.isMacOS;

  static const _startup = MethodChannel('anx/credentials');
  static Future<bool>? _opening;
  static bool _locked = false;
  static bool get locked => _locked;
  static const lockedMessage = '本次未解锁本机密钥。请重新打开阅读器并授权。';

  // Both successful and denied attempts are final for this process. A
  // credential failure cannot trigger another prompt from a different tab.
  static Future<bool> openSession() => _opening ??= _openOnce();

  static Future<bool> _openOnce() async {
    try {
      if (await _startup.invokeMethod<bool>('open') == true) return true;
    } on PlatformException {
      // Keep local reading available even when Keychain access is denied.
    } on MissingPluginException {
      // Never fall back to an unprotected store.
    }
    _locked = true;
    return false;
  }

  static Future<void> _requireSession() async {
    final opening = _opening;
    if (opening != null && !await opening) throw StateError(lockedMessage);
  }

  static bool deferSettingsRead(DeviceStore store) =>
      Platform.isMacOS &&
      store is SystemDeviceStore &&
      (_opening == null || locked);

  FlutterSecureStorage get _plugin {
    if (!(Platform.isIOS || Platform.isWindows || Platform.isLinux)) {
      throw UnsupportedError('Secure storage unavailable');
    }
    return _storage;
  }

  @override
  Future<String?> read() async {
    if (Platform.isMacOS) await _requireSession();
    return _native
        ? _channel.invokeMethod<String>('read')
        : _plugin.read(key: _name);
  }

  @override
  Future<void> write(String value) async {
    if (Platform.isMacOS) await _requireSession();
    if (_native) {
      await _channel.invokeMethod<void>('write', value);
    } else {
      await _plugin.write(key: _name, value: value);
    }
    if (await read() != value) throw StateError('Device write not confirmed');
  }

  @override
  Future<void> delete() async {
    if (Platform.isMacOS) await _requireSession();
    if (_native) {
      await _channel.invokeMethod<void>('delete');
    } else {
      await _plugin.delete(key: _name);
    }
    if (await read() != null) throw StateError('Device deletion not confirmed');
  }
}
