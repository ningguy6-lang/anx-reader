import AppKit
import Darwin

let bundleID = "com.anxcye.anxReader.vaultNative"
let files = FileManager.default

func fail(_ message: String) -> NSError {
    NSError(domain: "VaultInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

func checkIdentity(_ app: URL) throws {
    let values = try app.resourceValues(forKeys: [.isSymbolicLinkKey])
    guard values.isSymbolicLink == false, Bundle(url: app)?.bundleIdentifier == bundleID else {
        throw fail("Unexpected application at \(app.path)")
    }
}

func install(source: URL, directory: URL) throws {
    let target = directory.appendingPathComponent("Anx Reader Vault.app")
    let staging = directory.appendingPathComponent(".vault-install-\(UUID().uuidString)")
    try files.createDirectory(at: staging, withIntermediateDirectories: false)
    defer {
        do { try files.removeItem(at: staging) }
        catch { fputs("Could not clean up \(staging.path): \(error)\n", stderr) }
    }
    let candidate = staging.appendingPathComponent(target.lastPathComponent)
    try files.copyItem(at: source, to: candidate)
    try checkIdentity(candidate)
    let pin = files.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Anx Reader Vault/Signing/identity.sha1")
    let fingerprint = try String(contentsOf: pin, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard fingerprint.range(of: "^[0-9A-F]{40}$", options: .regularExpression) != nil else {
        throw fail("Invalid Vault signing certificate fingerprint")
    }
    let verify = Process()
    verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    verify.arguments = ["--verify", "--deep", "--strict",
                        "-R=certificate leaf = H\"\(fingerprint)\"", candidate.path]
    try verify.run()
    verify.waitUntilExit()
    guard verify.terminationStatus == 0 else { throw fail("Signature verification failed") }

    let replacing = files.fileExists(atPath: target.path)
    if replacing {
        try checkIdentity(target)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        if running.contains(where: { $0.bundleURL?.standardizedFileURL.path == target.standardizedFileURL.path }) {
            throw fail("Quit Anx Reader Vault before updating. The installed app is unchanged.")
        }
    }
    // Swap on the same volume so a failed install leaves the current bundle intact.
    let flags = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
    guard renamex_np(candidate.path, target.path, flags) == 0 else {
        throw fail(String(cString: strerror(errno)))
    }
    print("Installed \(target.path)")
}

do {
    guard CommandLine.arguments.count == 3 else {
        throw fail("Usage: install_macos.swift <app> <directory>")
    }
    try install(source: URL(fileURLWithPath: CommandLine.arguments[1]),
                directory: URL(fileURLWithPath: CommandLine.arguments[2]))
} catch {
    fputs("\(error.localizedDescription)\n", stderr)
    exit(1)
}
