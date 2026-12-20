// Run on macOS with swiftc alongside macos/Runner/CredentialSession.swift.
// Intentionally no Security.framework calls or application launch.
import Foundation

private enum Failure: Error { case unavailable, unexpected }

private final class Item: CredentialItem {
  var value: String?
  var deny = false, failSave = false
  var reads = 0, writes = 0
  init(_ value: String? = nil) { self.value = value }
  func read() throws -> String? {
    reads += 1
    if deny { throw Failure.unavailable }
    return value
  }
  func write(_ content: String, create: Bool) throws {
    writes += 1
    guard !failSave, create == (value == nil) else { throw Failure.unavailable }
    value = content
  }
}

private func check(_ success: Bool) throws {
  if !success { throw Failure.unexpected }
}
private func rejects(_ action: () throws -> Void) throws {
  do { try action() } catch { return }
  throw Failure.unexpected
}

@main
struct CredentialSessionTests {
  static func main() throws {
    let names = Set(CredentialSession.channels.values)
    try check(names.count == 8)
    let shared = Item()
    func session() -> CredentialSession { CredentialSession(shared: shared) }
    let fresh = session()
    try rejects { _ = try fresh.read("ai") }
    try fresh.open()
    try check(shared.reads == 1 && shared.writes == 0)
    for name in names {
      try check(try fresh.read(name) == nil)
      try fresh.replace(name, with: "fixture-" + name)
    }
    try rejects { try fresh.replace("unknown", with: "ignored") }
    try check(shared.reads == 1)
    let count = shared.reads
    let ready = session()
    for _ in 0..<10 {
      try ready.open()
      for name in names { try check(try ready.read(name) == "fixture-" + name) }
    }
    try check(shared.reads == count + 1)
    let writes = shared.writes
    try ready.replace("ai", with: "fixture-ai")
    try check(shared.writes == writes)
    try ready.replace("unlock", with: nil)
    try ready.replace("voice", with: "updated")
    try check(shared.reads == count + 1)
    shared.failSave = true
    try rejects { try ready.replace("voice", with: "discard") }
    try check(try ready.read("voice") == "updated")
    shared.failSave = false
    let next = session()
    try next.open()
    try check(try next.read("unlock") == nil)
    try check(try next.read("history") == "fixture-history")
    try check(try next.read("voice") == "updated")
    shared.deny = true
    let locked = session()
    let attempts = shared.reads
    for _ in 0..<10 { try rejects { try locked.open() } }
    for name in names {
      try rejects { _ = try locked.read(name) }
      try rejects { try locked.replace(name, with: nil) }
    }
    try check(shared.reads == attempts + 1)
    shared.deny = false
    let recovered = session()
    try recovered.open()
    try check(try recovered.read("voice") == "updated")
    let corrupt = Item("not a credential record")
    let broken = CredentialSession(shared: corrupt)
    try rejects { try broken.open() }
    try rejects { try broken.replace("ai", with: "discard") }
    try rejects { try broken.open() }
    try check(corrupt.reads == 1 && corrupt.writes == 0)
    print("Credential session tests passed")
  }
}
