import Cocoa
import CryptoKit
import LocalAuthentication
import Security
import FlutterMacOS

// The menu shortcut also works when WKWebView is the first responder.
// Install it only while the Flutter voice overlay is listening.
private final class VoiceMenuShortcut: NSObject, FlutterStreamHandler {
  private weak var window: NSWindow?
  private var activate: FlutterEventSink?
  private var keyMonitor: Any?
  private var binding: FlutterMethodChannel?
  private lazy var item: NSMenuItem = {
    let item = NSMenuItem(title: "语音助手", action: #selector(openAssistant), keyEquivalent: "")
    item.target = self
    return item
  }()

  init(window: NSWindow) {
    self.window = window
    super.init()
  }

  func register(with messenger: FlutterBinaryMessenger) {
    binding = FlutterMethodChannel(name: "anx/voice/binding", binaryMessenger: messenger)
    binding?.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(FlutterMethodNotImplemented) }
      switch call.method {
      case "set":
        guard let code = call.arguments as? String, self.update(code) else {
          return result(FlutterError(code: "shortcut", message: "Invalid shortcut", details: nil))
        }
      case "capture":
        self.capture(call.arguments as? Bool == true)
      default:
        return result(FlutterMethodNotImplemented)
      }
      result(nil)
    }
  }

  private let modifiers: [(String, NSEvent.ModifierFlags)] = [
    ("meta", .command), ("control", .control), ("alt", .option), ("shift", .shift)
  ]

  private func update(_ code: String) -> Bool {
    var parts = code.components(separatedBy: "+")
    guard let key = parts.popLast() else { return false }
    let equivalent: String
    if key.count == 1 && "abcdefghijklmnopqrstuvwxyz0123456789".contains(key) {
      equivalent = key
    } else if key.hasPrefix("f"), let n = Int(key.dropFirst()), (1...12).contains(n),
              let scalar = UnicodeScalar(NSF1FunctionKey + n - 1) {
      equivalent = String(scalar)
    } else {
      return false
    }
    var flags: NSEvent.ModifierFlags = []
    for (name, flag) in modifiers where parts.contains(name) { flags.insert(flag) }
    item.keyEquivalent = equivalent
    item.keyEquivalentModifierMask = flags
    return true
  }

  // Only intercept chords in our own key window while editing. AppKit normally
  // handles menu shortcuts (including Quit) before Flutter receives the key.
  private func capture(_ enabled: Bool) {
    if let current = keyMonitor {
      NSEvent.removeMonitor(current)
      keyMonitor = nil
    }
    guard enabled else { return }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self = self, let window = self.window,
            NSApp.keyWindow === window, event.window === window,
            let raw = event.characters(byApplyingModifiers: [])?.lowercased(),
            let value = raw.unicodeScalars.first else { return event }
      let flags = event.modifierFlags
      let function = Int(value.value) - NSF1FunctionKey + 1
      let key: String
      if (1...12).contains(function) {
        key = "f\(function)"
      } else if !flags.intersection([.command, .control, .option]).isEmpty,
                raw.count == 1 && "abcdefghijklmnopqrstuvwxyz0123456789".contains(raw) {
        key = raw
      } else {
        return event
      }
      if !event.isARepeat {
        var keys = self.modifiers.compactMap { flags.contains($0.1) ? $0.0 : nil }
        keys.append(key)
        self.binding?.invokeMethod("key", arguments: keys.joined(separator: "+"))
      }
      return nil
    }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    activate = events
    if let menu = NSApp.mainMenu?.items.first?.submenu, item.menu == nil {
      let preferences = menu.items.firstIndex { $0.keyEquivalent == "," }
      menu.insertItem(item, at: preferences.map { $0 + 1 } ?? menu.numberOfItems)
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    capture(false)
    item.menu?.removeItem(item)
    activate = nil
    return nil
  }

  @objc private func openAssistant() {
    guard let window = window, NSApp.keyWindow === window else { return }
    if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
    activate?(true)
  }
}

class MainFlutterWindow: NSWindow, FlutterStreamHandler {
  private var closeBook: FlutterEventSink?
  private lazy var voiceShortcut = VoiceMenuShortcut(window: self)

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    closeBook = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    closeBook = nil
    return nil
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // Intercept only while the Flutter reader is subscribed, even when the
    // embedded book view has keyboard focus.
    if let closeBook = closeBook, event.type == .keyDown,
       event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
       event.charactersIgnoringModifiers?.lowercased() == "w" {
      if !event.isARepeat { closeBook(true) }
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    FlutterEventChannel(name: "anx/reader/close", binaryMessenger: flutterViewController.engine.binaryMessenger)
      .setStreamHandler(self)
    voiceShortcut.register(with: flutterViewController.engine.binaryMessenger)
    FlutterEventChannel(name: "anx/voice/shortcut", binaryMessenger: flutterViewController.engine.binaryMessenger)
      .setStreamHandler(voiceShortcut)

    for (channel, service) in [("anx/vault-device", "com.anxcye.anxReader.vaultNative.unlock.v1"),
                               ("anx/voice-device", "com.anxcye.anxReader.vaultNative.voice.v1"),
                               ("anx/ai-device", "com.anxcye.anxReader.vaultNative.ai.v1"),
                               ("anx/tts-doubao-device", "com.anxcye.anxReader.vaultNative.tts.doubao.v1"),
                               ("anx/tts-minimax-device", "com.anxcye.anxReader.vaultNative.tts.minimax.v1"),
                               ("anx/tts-elevenlabs-device", "com.anxcye.anxReader.vaultNative.tts.elevenlabs.v1"),
                               ("anx/conversion-device", "com.anxcye.anxReader.vaultNative.conversion.v1")] {
      let keychain = DeviceKeychain(service: service)
      FlutterMethodChannel(name: channel, binaryMessenger: flutterViewController.engine.binaryMessenger)
      .setMethodCallHandler { call, result in
        do {
          switch call.method {
          case "contains": result(keychain.contains())
          case "read": result(try keychain.read())
          case "write":
            guard let value = call.arguments as? String else { throw DeviceKeychain.Failure.invalid }
            try keychain.write(value)
            result(nil)
          case "delete":
            try keychain.delete()
            result(nil)
          default: result(FlutterMethodNotImplemented)
          }
        } catch {
          result(FlutterError(code: "keychain", message: "Keychain unavailable", details: nil))
        }
      }
    }

    super.awakeFromNib()
  }
}

// A locally signed Mac app has no Apple application-identifier entitlement.
// On Secure Enclave Macs store only a hardware-sealed item in login Keychain.
// Without an enclave require the data-protection Keychain (no weaker fallback).
struct DeviceKeychain {
  enum Failure: Error { case invalid }
  let service: String
  let hardware = SecureEnclave.isAvailable
  var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: service,
     kSecAttrAccount as String: "device",
     kSecAttrSynchronizable as String: false,
     kSecUseDataProtectionKeychain as String: !hardware]
  }

  struct Envelope: Codable {
    let deviceKey, ephemeralPublicKey, ciphertext: Data
  }

  private func wrappingKey(_ key: SecureEnclave.P256.KeyAgreement.PrivateKey,
                                  _ pub: P256.KeyAgreement.PublicKey) throws -> SymmetricKey {
    let shared = try key.sharedSecretFromKeyAgreement(with: pub)
    return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(service.utf8),
                                         sharedInfo: pub.x963Representation, outputByteCount: 32)
  }

  func write(_ value: String) throws {
    var blob = Data(value.utf8)
    if hardware {
      guard let acl = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                       .privateKeyUsage, nil) else { throw Failure.invalid }
      let device = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: acl)
      let pub = P256.KeyAgreement.PrivateKey().publicKey
      let sealed = try AES.GCM.seal(blob, using: wrappingKey(device, pub))
      guard let ciphertext = sealed.combined else { throw Failure.invalid }
      blob = try JSONEncoder().encode(Envelope(deviceKey: device.dataRepresentation,
                                                ephemeralPublicKey: pub.x963Representation,
                                                ciphertext: ciphertext))
    }
    let fields: [String: Any] = [kSecValueData as String: blob,
                                 kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
    var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Failure.invalid }
  }

  // Browsing settings only needs to know whether a record exists. Never
  // request password data or unwrap a Secure Enclave key for this lookup.
  func contains() -> Bool {
    var lookup = query
    let context = LAContext()
    context.interactionNotAllowed = true
    lookup[kSecUseAuthenticationContext as String] = context
    lookup[kSecReturnAttributes as String] = true
    var attributes: CFTypeRef?
    // Treat a failed probe as requiring an explicit read, never an empty store.
    return SecItemCopyMatching(lookup as CFDictionary, &attributes) != errSecItemNotFound
  }

  func read() throws -> String? {
    var lookup = query
    lookup[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(lookup as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, var data = item as? Data else { throw Failure.invalid }
    if hardware {
      let envelope = try JSONDecoder().decode(Envelope.self, from: data)
      let device = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: envelope.deviceKey)
      let pub = try P256.KeyAgreement.PublicKey(x963Representation: envelope.ephemeralPublicKey)
      data = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.ciphertext), using: wrappingKey(device, pub))
    }
    guard let value = String(data: data, encoding: .utf8) else { throw Failure.invalid }
    return value
  }

  func delete() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.invalid }
  }
}
