import AppKit
import IOKit.pwr_mgt
import SwiftUI

/// A process assertion that keeps the Mac from sleeping, as `pmset -g assertions` lists.
/// Locking the screen without closing the lid leaves these in force (measured: audio
/// output held the Mac awake for hours on battery).
struct SleepBlocker: Equatable, Identifiable {
    let id: String
    let process: String
    let reason: String
}

enum SleepBlockers {
    static let blockingTypes: Set<String> = ["PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion"]

    @MainActor
    static func current() -> [SleepBlocker] {
        var copied: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&copied) == kIOReturnSuccess,
              let byProcess = copied?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return decode(byProcess, name: processName)
    }

    /// powerd's own assertions ("while display is on") are system policy and end with the display.
    static func decode(_ byProcess: [NSNumber: [[String: Any]]], name: (Int32) -> String?) -> [SleepBlocker] {
        byProcess.flatMap { pid, assertions in
            assertions.compactMap { assertion -> SleepBlocker? in
                guard let type = assertion["AssertType"] as? String, blockingTypes.contains(type) else { return nil }
                let owner = assertion["Process Name"] as? String ?? name(pid.int32Value) ?? "PID \(pid)"
                guard owner != "powerd" else { return nil }
                let client = (assertion["AssertionOnBehalfOfPID"] as? NSNumber).flatMap { name($0.int32Value) }
                let resources = assertion["ResourcesUsed"] as? [String] ?? []
                let reason = resources.contains("audio-out") ? "오디오 출력"
                    : resources.contains("audio-in") ? "오디오 입력"
                    : assertion["AssertName"] as? String ?? type
                let id = (assertion["GlobalUniqueID"] as? NSNumber)?.stringValue ?? "\(pid)-\(type)-\(reason)"
                return SleepBlocker(id: id, process: client.map { "\($0) · \(owner)" } ?? owner, reason: reason)
            }
        }.sorted { ($0.process, $0.id) < ($1.process, $1.id) }
    }

    @MainActor
    private static func processName(_ pid: Int32) -> String? {
        if let name = NSRunningApplication(processIdentifier: pid)?.localizedName { return name }
        var buffer = [UInt8](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }
}

/// Lists current sleep blockers in Settings › Sleep; read on appear and on demand.
struct SleepBlockersCard: View {
    @State private var blockers: [SleepBlocker] = []
    @State private var checkedAt: Date?
    var body: some View {
        ReferenceCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("지금 잠자기를 막는 항목").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("새로 고침") { refresh() }.controlSize(.small)
                }
                if blockers.isEmpty {
                    Text("없음 · 유휴 시간이 지나면 잠자기에 들어갑니다.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(blockers) { blocker in
                    HStack(alignment: .top) {
                        Text(blocker.process)
                        Spacer()
                        Text(blocker.reason).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
                    }.font(.caption).textSelection(.enabled)
                }
                Text("화면만 잠그면 위 항목이 유휴 잠자기를 막아 배터리가 계속 줄 수 있습니다. 덮개를 닫으면 대부분 잠자기에 들어갑니다. 확인: \(checkedAt?.formatted(date: .omitted, time: .standard) ?? "N/A")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { refresh() }
    }
    private func refresh() {
        blockers = SleepBlockers.current()
        checkedAt = Date()
    }
}
