import AppKit
import CryptoKit

/// The latest public GitHub release, as `Scripts/release.sh` publishes it:
/// tag `v<version>-build<N>` with `MacCharge.zip`, `.sha256` and `.sig`.
enum UpdateRelease {
    struct Info: Equatable, Sendable {
        let build: Int
        let zipURL: URL
        let checksumURL: URL
        let signatureURL: URL
        let notes: String
    }
    /// Ed25519 public key of the release key kept in the developer's Keychain
    /// (`Scripts/sign-update.swift`). A compromised GitHub account cannot sign.
    static let signingKey = "kAy8KXjyQ3kyNTk0LADSt6SYnXjGq1H7B558AtUBF18="
    static let api = URL(string: "https://api.github.com/repos/Grikko-sec/MacCharge/releases/latest")!
    static let downloadPrefix = "/Grikko-sec/MacCharge/releases/download/"
    static let zipName = "MacCharge.zip"

    static func parse(_ data: Data) -> Info? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["draft"] as? Bool != true, json["prerelease"] as? Bool != true,
              let tag = json["tag_name"] as? String, let build = build(fromTag: tag),
              let assets = json["assets"] as? [[String: Any]] else { return nil }
        func asset(_ name: String) -> URL? {
            guard let link = assets.first(where: { $0["name"] as? String == name })?["browser_download_url"] as? String,
                  let url = URL(string: link), url.scheme == "https", url.host == "github.com",
                  url.path.hasPrefix(downloadPrefix) else { return nil }
            return url
        }
        guard let zip = asset(zipName), let checksum = asset(zipName + ".sha256"),
              let signature = asset(zipName + ".sig") else { return nil }
        return Info(build: build, zipURL: zip, checksumURL: checksum, signatureURL: signature,
                    notes: notes(from: json["body"] as? String ?? ""))
    }

    /// Release notes as shown in the app: trimmed and capped.
    static func notes(from body: String) -> String {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > 600 ? String(text.prefix(600)) + "…" : text
    }

    /// True when `signature` (base64) is the release key's Ed25519 signature of `data`.
    static func isAuthentic(_ data: Data, signature: String, publicKey: String = signingKey) -> Bool {
        guard let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let signature = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return key.isValidSignature(signature, for: data)
    }

    static func build(fromTag tag: String) -> Int? {
        guard let marker = tag.range(of: "-build", options: .backwards),
              let build = Int(tag[marker.upperBound...]), build > 0 else { return nil }
        return build
    }

    /// `shasum -a 256` output: the first field must be 64 hex digits.
    static func checksum(fromFile text: String) -> String? {
        guard let first = text.split(whereSeparator: \.isWhitespace).first?.lowercased(),
              first.count == 64, first.allSatisfy(\.isHexDigit) else { return nil }
        return first
    }
}

enum UpdateError: Error, LocalizedError {
    case download, checksum, authenticity, bundle, signature, script, location
    var errorDescription: String? {
        switch self {
        case .download: "새 버전을 내려받지 못했습니다."
        case .checksum: "내려받은 파일의 체크섬이 맞지 않습니다."
        case .authenticity: "내려받은 파일의 배포 서명이 맞지 않아 설치하지 않았습니다."
        case .bundle: "내려받은 앱의 ID 또는 빌드 번호가 맞지 않습니다."
        case .signature: "내려받은 앱의 서명 검증에 실패했습니다."
        case .script: "앱 교체를 시작하지 못했습니다."
        case .location: "앱이 있는 폴더에 쓸 수 없습니다. 응용 프로그램 폴더로 옮긴 뒤 다시 시도하세요."
        }
    }
}

/// Checks GitHub for a newer build at launch and every 6 hours; installs only when
/// the user presses the update button. The current app is replaced after it quits
/// and restored if the copy fails.
@MainActor
final class AppUpdater: ObservableObject {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(Int)
        case installing
        case failed(String)
    }
    static let shared = AppUpdater()
    @Published private(set) var phase: Phase = .idle
    /// Notes of the newer release, shown next to the install button.
    @Published private(set) var releaseNotes = ""
    private var latest: UpdateRelease.Info?
    private var timer: Timer?
    let currentBuild = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0

    func start() {
        guard timer == nil else { return }
        Self.removeWorkDirectories()
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { AppUpdater.shared.check() }
        }
    }

    /// Automatic checks stay silent unless a newer build exists; a manual check
    /// (`userInitiated`) also reports "up to date" or a failed lookup.
    func check(userInitiated: Bool = false) {
        Task { await checkNow(userInitiated: userInitiated) }
    }

    private func checkNow(userInitiated: Bool) async {
        guard phase != .installing, phase != .checking else { return }
        let before = phase
        if userInitiated { phase = .checking }
        var request = URLRequest(url: UpdateRelease.api)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let result = try? await URLSession.shared.data(for: request)
        let status = (result?.1 as? HTTPURLResponse)?.statusCode
        let info = status == 200 ? result.flatMap { UpdateRelease.parse($0.0) } : nil
        guard let info, info.build > currentBuild else {
            // 404 means no release has been published yet: nothing newer.
            if userInitiated { phase = info != nil || status == 404 ? .upToDate : .failed("업데이트 정보를 확인하지 못했습니다.") }
            else if before == .checking { phase = .idle }
            return
        }
        latest = info
        releaseNotes = info.notes
        if case .failed = before, !userInitiated { return }
        phase = .available(info.build)
        let key = "notifiedUpdateBuild"
        guard UserDefaults.standard.integer(forKey: key) != info.build else { return }
        UserDefaults.standard.set(info.build, forKey: key)
        SystemNotification.post(id: "MacCharge.update", title: "MacCharge 업데이트 (빌드 \(info.build))",
            body: "메뉴바 MacCharge를 열고 ‘업데이트’를 누르면 설치 후 다시 실행합니다.")
    }

    func install() {
        guard let info = latest, phase != .installing else { check(userInitiated: true); return }
        phase = .installing
        let appPath = Bundle.main.bundlePath
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let pid = ProcessInfo.processInfo.processIdentifier
        Task {
            do {
                try await Self.prepareAndSwap(info, appPath: appPath, bundleID: bundleID, pid: pid)
                NSApp.terminate(nil)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private nonisolated static let workPrefix = "MacChargeUpdate-"

    /// Downloads from earlier attempts, including the one that installed this build.
    private static func removeWorkDirectories() {
        let temporary = FileManager.default.temporaryDirectory
        for item in (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
        where item.hasPrefix(workPrefix) {
            try? FileManager.default.removeItem(at: temporary.appendingPathComponent(item))
        }
    }

    private nonisolated static func prepareAndSwap(_ info: UpdateRelease.Info, appPath: String,
                                                   bundleID: String, pid: Int32) async throws {
        // The swap script moves the bundle within its folder; fail here instead of after quitting.
        guard appPath.hasSuffix(".app"),
              FileManager.default.isWritableFile(atPath: (appPath as NSString).deletingLastPathComponent) else {
            throw UpdateError.location
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("\(workPrefix)\(info.build)")
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        guard let (sumData, _) = try? await URLSession.shared.data(from: info.checksumURL),
              let expected = UpdateRelease.checksum(fromFile: String(decoding: sumData, as: UTF8.self)),
              let (signature, _) = try? await URLSession.shared.data(from: info.signatureURL),
              let (downloaded, _) = try? await URLSession.shared.download(from: info.zipURL) else { throw UpdateError.download }
        let zip = work.appendingPathComponent(UpdateRelease.zipName)
        try FileManager.default.moveItem(at: downloaded, to: zip)
        let zipData = try Data(contentsOf: zip, options: .mappedIfSafe)
        guard SHA256.hash(data: zipData).map({ String(format: "%02x", $0) }).joined() == expected else { throw UpdateError.checksum }
        guard UpdateRelease.isAuthentic(zipData, signature: String(decoding: signature, as: UTF8.self)) else {
            throw UpdateError.authenticity
        }
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path]) else { throw UpdateError.download }
        let fresh = work.appendingPathComponent("MacCharge.app")
        guard let plist = Bundle(url: fresh)?.infoDictionary, plist["CFBundleIdentifier"] as? String == bundleID,
              plist["CFBundleVersion"] as? String == String(info.build) else { throw UpdateError.bundle }
        guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", fresh.path]) else { throw UpdateError.signature }
        let script = work.appendingPathComponent("swap.sh")
        try swapScript.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [script.path, String(pid), appPath, fresh.path]
        do { try process.run() } catch { throw UpdateError.script }
    }

    /// Waits for this app to quit, swaps the bundle (rolling back a failed copy), relaunches.
    /// If the bundle cannot be moved aside, it is left untouched.
    nonisolated static let swapScript = """
    #!/bin/zsh
    pid=$1 app=$2 new=$3
    while kill -0 $pid 2>/dev/null; do sleep 0.2; done
    rm -rf "$app.old"
    if mv "$app" "$app.old"; then
      if /usr/bin/ditto "$new" "$app"; then
        rm -rf "$app.old"
        /usr/bin/xattr -dr com.apple.quarantine "$app" 2>/dev/null
      else
        rm -rf "$app"; mv "$app.old" "$app"
      fi
    fi
    /usr/bin/open "$app"
    """

    private nonisolated static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
