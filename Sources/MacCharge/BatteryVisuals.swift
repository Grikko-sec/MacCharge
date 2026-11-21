import SwiftUI

/// Current observations only; these views never retain samples or drive a timer.
struct BatteryPowerFlow: View {
    let adapter: Bool?
    let state: ChargeState
    let stateText: String
    let stale: Bool
    var drawingBattery = false
    private var connected: Bool { adapter == true }
    private var charging: Bool { state == .charging }
    private var discharging: Bool { state == .discharging || drawingBattery }
    /// The adapter is attached but the pack, not the adapter, is supplying the Mac.
    private var adapterIdle: Bool { connected && drawingBattery }
    private var tint: Color {
        if stale || state == .unknown { return .secondary }
        if charging || state == .fullyCharged { return .green }
        return discharging ? .blue : .orange
    }
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            node("powerplug.fill", title: "어댑터", subtitle: adapter.map { $0 ? "연결됨" : "분리됨" } ?? "N/A",
                 tint: connected && !stale ? .green : .secondary)
            connector(adapterIdle ? "pause.fill" : connected ? "arrow.right" : "minus", active: connected && !adapterIdle, color: .green)
            node("laptopcomputer", title: "Mac", subtitle: adapter.map { $0 && !drawingBattery ? "외부 전원" : "배터리 전원" } ?? "N/A",
                 tint: connected && !adapterIdle && !stale ? .green : .secondary)
            connector(charging ? "arrow.right" : discharging ? "arrow.left" : connected ? "pause.fill" : "minus",
                      active: charging || discharging)
            node(charging ? "battery.100percent.bolt" : "battery.100percent", title: "배터리", subtitle: stateText, tint: tint)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("전원 흐름 · 어댑터 \(adapter.map { $0 ? "연결" : "분리" } ?? "N/A") · \(stateText)\(stale ? " · 이전 값" : "")")
    }
    private func node(_ icon: String, title: String, subtitle: String, tint: Color) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 23)).foregroundStyle(tint)
                .frame(width: 56, height: 48)
                .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            Text(title).font(.caption.weight(.medium))
            Text(subtitle).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity)
    }
    private func connector(_ icon: String, active: Bool, color: Color? = nil) -> some View {
        let ink = color ?? tint
        return HStack(spacing: 3) {
            Capsule().fill(active && !stale ? ink.opacity(0.45) : Color.secondary.opacity(0.2)).frame(height: 2)
            Image(systemName: icon).font(.caption).foregroundStyle(active && !stale ? ink : .secondary)
            Capsule().fill(active && !stale ? ink.opacity(0.45) : Color.secondary.opacity(0.2)).frame(height: 2)
        }.frame(minWidth: 25, maxWidth: 100).padding(.top, 19)
    }
}
