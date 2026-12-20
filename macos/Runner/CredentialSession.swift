import Foundation
import CryptoKit

protocol CredentialItem {
  func read() throws -> String?
  func write(_ value: String, create: Bool) throws
}

// All operations run on one serial queue. Only the startup channel can unlock
// the session. Feature channels can never retry a denied Keychain read.
final class CredentialSession {
  enum Failure: Error { case locked, invalid }
  static let channels = [
    "anx/vault-device": "unlock", "anx/history-device": "history",
    "anx/voice-device": "voice", "anx/ai-device": "ai",
    "anx/tts-doubao-device": "tts.doubao", "anx/tts-minimax-device": "tts.minimax",
    "anx/tts-elevenlabs-device": "tts.elevenlabs", "anx/conversion-device": "conversion"
  ]

  private static let names = Set(channels.values)
  private let shared: CredentialItem
  private let memoryKey = SymmetricKey(size: .bits256)
  private var cache: [String: AES.GCM.SealedBox]?
  private var persisted = false
  private var attempted = false

  init(shared: CredentialItem) {
    self.shared = shared
  }

  private func seal(_ value: String, for name: String) throws -> AES.GCM.SealedBox {
    try AES.GCM.seal(Data(value.utf8), using: memoryKey, authenticating: Data(name.utf8))
  }

  private func unseal(_ value: AES.GCM.SealedBox, for name: String) throws -> String {
    let data = try AES.GCM.open(value, using: memoryKey, authenticating: Data(name.utf8))
    return String(decoding: data, as: UTF8.self)
  }

  func open() throws {
    if cache != nil { return }
    guard !attempted else { throw Failure.locked }
    attempted = true
    var encrypted = [String: AES.GCM.SealedBox]()
    if let raw = try shared.read() {
      let records = try JSONDecoder().decode([String: String].self, from: Data(raw.utf8))
      guard Set(records.keys).isSubset(of: Self.names) else { throw Failure.invalid }
      for (name, value) in records { encrypted[name] = try seal(value, for: name) }
      persisted = true
    }
    cache = encrypted
  }

  func read(_ name: String) throws -> String? {
    guard Self.names.contains(name), let cache = cache else { throw Failure.locked }
    guard let value = cache[name] else { return nil }
    return try unseal(value, for: name)
  }

  func replace(_ name: String, with value: String?) throws {
    if try read(name) == value { return }
    guard var next = cache else { throw Failure.locked }
    next[name] = try value.map { try seal($0, for: name) }
    var records = [String: String]()
    for (key, box) in next { records[key] = try unseal(box, for: key) }
    // Publish only after the write succeeds. A missing or inaccessible
    // existing item must never be silently replaced by a new one.
    let encoded = String(decoding: try JSONEncoder().encode(records), as: UTF8.self)
    try shared.write(encoded, create: !persisted)
    persisted = true
    cache = next
  }
}
