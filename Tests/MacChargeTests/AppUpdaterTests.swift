import CryptoKit
import Foundation
import Testing
@testable import MacCharge

private func releaseJSON(tag: String = "v1.0.0-build29", host: String = "github.com",
                         repo: String = "Grikko-sec/MacCharge", checksum: Bool = true,
                         signature: Bool = true, prerelease: Bool = false, body: String? = nil) -> Data {
    func asset(_ name: String) -> [String: Any] {
        ["name": name, "browser_download_url": "https://\(host)/\(repo)/releases/download/\(tag)/\(name)"]
    }
    var assets = [asset("MacCharge.zip"), asset("MacCharge-1.0.dmg")]
    if checksum { assets.append(asset("MacCharge.zip.sha256")) }
    if signature { assets.append(asset("MacCharge.zip.sig")) }
    var json: [String: Any] = ["tag_name": tag, "draft": false, "prerelease": prerelease, "assets": assets]
    if let body { json["body"] = body }
    return try! JSONSerialization.data(withJSONObject: json)
}

@Test func releaseParsingReadsBuildAndAssets() throws {
    let info = try #require(UpdateRelease.parse(releaseJSON()))
    #expect(info.build == 29)
    #expect(info.zipURL.lastPathComponent == "MacCharge.zip")
    #expect(info.checksumURL.lastPathComponent == "MacCharge.zip.sha256")
    #expect(info.signatureURL.lastPathComponent == "MacCharge.zip.sig")
    #expect(info.notes.isEmpty)
    let noted = try #require(UpdateRelease.parse(releaseJSON(body: "  빌드 32: 업데이트 서명 검증\n")))
    #expect(noted.notes == "빌드 32: 업데이트 서명 검증")
    #expect(UpdateRelease.notes(from: String(repeating: "가", count: 700)).count == 601)
}

@Test func releaseParsingRejectsUntrustedOrIncompleteReleases() {
    #expect(UpdateRelease.parse(releaseJSON(host: "example.com")) == nil)
    #expect(UpdateRelease.parse(releaseJSON(repo: "someone/MacCharge")) == nil)
    #expect(UpdateRelease.parse(releaseJSON(checksum: false)) == nil)
    #expect(UpdateRelease.parse(releaseJSON(signature: false)) == nil)
    #expect(UpdateRelease.parse(releaseJSON(prerelease: true)) == nil)
    #expect(UpdateRelease.parse(releaseJSON(tag: "v1.0.0")) == nil)
    #expect(UpdateRelease.parse(Data("not json".utf8)) == nil)
}

@Test func releaseTagAndChecksumFormats() {
    #expect(UpdateRelease.build(fromTag: "v1.0.0-build25") == 25)
    #expect(UpdateRelease.build(fromTag: "v1.0.0-buildX") == nil)
    #expect(UpdateRelease.build(fromTag: "v1.0.0-build0") == nil)
    let hex = String(repeating: "ab", count: 32)
    #expect(UpdateRelease.checksum(fromFile: "\(hex.uppercased())  MacCharge.zip\n") == hex)
    #expect(UpdateRelease.checksum(fromFile: "abc  MacCharge.zip") == nil)
    #expect(UpdateRelease.checksum(fromFile: "") == nil)
}

/// Runs the real swap script against throwaway bundles; `open` is replaced so
/// nothing is launched.
private func runSwap(appParentWritable: Bool = true, newBundleExists: Bool = true) throws -> (root: URL, app: URL, old: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacChargeSwapTest-\(UUID().uuidString)")
    let parent = root.appendingPathComponent("Applications"), work = root.appendingPathComponent("work")
    let app = parent.appendingPathComponent("MacCharge.app"), fresh = work.appendingPathComponent("MacCharge.app")
    for (bundle, text) in [(app, "old")] + (newBundleExists ? [(fresh, "new")] : []) {
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try text.write(to: bundle.appendingPathComponent("Contents/marker"), atomically: true, encoding: .utf8)
    }
    if !newBundleExists { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) }
    let script = work.appendingPathComponent("swap.sh")
    try AppUpdater.swapScript.replacingOccurrences(of: "/usr/bin/open", with: "/usr/bin/true")
        .write(to: script, atomically: true, encoding: .utf8)
    if !appParentWritable { try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent.path) }
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = [script.path, "999999", app.path, fresh.path]
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return (root, app, parent.appendingPathComponent("MacCharge.app.old"))
}

private func marker(_ app: URL) -> String? {
    try? String(contentsOf: app.appendingPathComponent("Contents/marker"), encoding: .utf8)
}

@Test func swapScriptReplacesTheApp() throws {
    let result = try runSwap()
    defer { try? FileManager.default.removeItem(at: result.root) }
    #expect(marker(result.app) == "new")
    #expect(!FileManager.default.fileExists(atPath: result.old.path))
}

@Test func swapScriptKeepsTheAppWhenItCannotBeMoved() throws {
    let result = try runSwap(appParentWritable: false)
    defer { try? FileManager.default.removeItem(at: result.root) }
    #expect(marker(result.app) == "old")
}

@Test func swapScriptRestoresTheAppWhenTheCopyFails() throws {
    let result = try runSwap(newBundleExists: false)
    defer { try? FileManager.default.removeItem(at: result.root) }
    #expect(marker(result.app) == "old")
    #expect(!FileManager.default.fileExists(atPath: result.old.path))
}

@Test func updateSignatureMustMatchTheReleaseKey() throws {
    let key = Curve25519.Signing.PrivateKey()
    let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
    let zip = Data("MacCharge.zip contents".utf8)
    let signature = try key.signature(for: zip).base64EncodedString()
    #expect(UpdateRelease.isAuthentic(zip, signature: signature + "\n", publicKey: publicKey))
    #expect(!UpdateRelease.isAuthentic(zip + Data([0]), signature: signature, publicKey: publicKey))
    let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
    #expect(!UpdateRelease.isAuthentic(zip, signature: signature, publicKey: other))
    #expect(!UpdateRelease.isAuthentic(zip, signature: "not base64", publicKey: publicKey))
    // The shipped key is a valid Ed25519 key, and a stranger's signature fails against it.
    #expect(Data(base64Encoded: UpdateRelease.signingKey).map { (try? Curve25519.Signing.PublicKey(rawRepresentation: $0)) != nil } == true)
    #expect(!UpdateRelease.isAuthentic(zip, signature: signature))
}
