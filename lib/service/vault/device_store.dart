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

  /// macOS can show a login Keychain prompt even when a field is obscured.
  /// null means this platform uses its regular settings read.
  static Future<bool?> settingsPresence(DeviceStore store) async {
    if (!Platform.isMacOS || store is! SystemDeviceStore) return null;
    return await store._channel.invokeMethod<bool>('contains') ?? true;
  }

  FlutterSecureStorage get _plugin {
    if (!(Platform.isIOS || Platform.isWindows || Platform.isLinux)) {
      throw UnsupportedError('Secure storage unavailable');
    }
    return _storage;
  }

  @override
  Future<String?> read() => _native
      ? _channel.invokeMethod<String>('read')
      : _plugin.read(key: _name);

  @override
  Future<void> write(String value) async {
    if (_native) {
      await _channel.invokeMethod<void>('write', value);
    } else {
      await _plugin.write(key: _name, value: value);
    }
    if (await read() != value) throw StateError('Device write not confirmed');
  }

  @override
  Future<void> delete() async {
    if (_native) {
      await _channel.invokeMethod<void>('delete');
    } else {
      await _plugin.delete(key: _name);
    }
    if (await read() != null) throw StateError('Device deletion not confirmed');
  }
}
