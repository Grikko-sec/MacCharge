import AppKit
import CryptoKit

/// The latest public GitHub release, as `Scripts/release.sh` publishes it:
/// tag `v<version>-build<N>` with `MacCharge.zip` and `MacCharge.zip.sha256`.
enum UpdateRelease {
    struct Info: Equatable, Sendable {
        let build: Int
        let zipURL: URL
        let checksumURL: URL
    }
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
        guard let zip = asset(zipName), let checksum = asset(zipName + ".sha256") else { return nil }
        return Info(build: build, zipURL: zip, checksumURL: checksum)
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
    case download, checksum, bundle, signature, script
    var errorDescription: String? {
        switch self {
        case .download: "새 버전을 내려받지 못했습니다."
        case .checksum: "내려받은 파일의 체크섬이 맞지 않습니다."
        case .bundle: "내려받은 앱의 ID 또는 빌드 번호가 맞지 않습니다."
        case .signature: "내려받은 앱의 서명 검증에 실패했습니다."
        case .script: "앱 교체를 시작하지 못했습니다."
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
    private var latest: UpdateRelease.Info?
    private var timer: Timer?
    let currentBuild = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0

    func start() {
        guard timer == nil else { return }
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

    private nonisolated static func prepareAndSwap(_ info: UpdateRelease.Info, appPath: String,
                                                   bundleID: String, pid: Int32) async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("MacChargeUpdate-\(info.build)")
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        guard let (sumData, _) = try? await URLSession.shared.data(from: info.checksumURL),
              let expected = UpdateRelease.checksum(fromFile: String(decoding: sumData, as: UTF8.self)),
              let (downloaded, _) = try? await URLSession.shared.download(from: info.zipURL) else { throw UpdateError.download }
        let zip = work.appendingPathComponent(UpdateRelease.zipName)
        try FileManager.default.moveItem(at: downloaded, to: zip)
        let digest = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe))
        guard digest.map({ String(format: "%02x", $0) }).joined() == expected else { throw UpdateError.checksum }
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

    /// Waits for this app to quit, swaps the bundle (rolling back on failure), relaunches.
    private nonisolated static let swapScript = """
    #!/bin/zsh
    pid=$1 app=$2 new=$3
    while kill -0 $pid 2>/dev/null; do sleep 0.2; done
    rm -rf "$app.old"
    if mv "$app" "$app.old" && /usr/bin/ditto "$new" "$app"; then
      rm -rf "$app.old"
    else
      rm -rf "$app"; mv "$app.old" "$app"
    fi
    /usr/bin/xattr -dr com.apple.quarantine "$app" 2>/dev/null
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
