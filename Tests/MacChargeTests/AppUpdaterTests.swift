import Foundation
import Testing
@testable import MacCharge

private func releaseJSON(tag: String = "v1.0.0-build29", host: String = "github.com",
                         repo: String = "Grikko-sec/MacCharge", checksum: Bool = true,
                         prerelease: Bool = false) -> Data {
    func asset(_ name: String) -> [String: Any] {
        ["name": name, "browser_download_url": "https://\(host)/\(repo)/releases/download/\(tag)/\(name)"]
    }
    var assets = [asset("MacCharge.zip"), asset("MacCharge-1.0.dmg")]
    if checksum { assets.append(asset("MacCharge.zip.sha256")) }
    return try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": false, "prerelease": prerelease, "assets": assets])
}

@Test func releaseParsingReadsBuildAndAssets() throws {
    let info = try #require(UpdateRelease.parse(releaseJSON()))
    #expect(info.build == 29)
    #expect(info.zipURL.lastPathComponent == "MacCharge.zip")
    #expect(info.checksumURL.lastPathComponent == "MacCharge.zip.sha256")
}

@Test func releaseParsingRejectsUntrustedOrIncompleteReleases() {
    #expect(UpdateRelease.parse(releaseJSON(host: "example.com")) == nil)
    #expect(UpdateRelease.parse(releaseJSON(repo: "someone/MacCharge")) == nil)
    #expect(UpdateRelease.parse(releaseJSON(checksum: false)) == nil)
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
