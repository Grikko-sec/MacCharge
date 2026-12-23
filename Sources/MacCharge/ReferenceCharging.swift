import SwiftUI

struct ReferenceCharging: View {
    @ObservedObject var model: BatteryViewModel
    var openFeatures: () -> Void
    private var blocked: Bool { model.isPreparingRemoval || ![80, 85, 90, 95, 100].contains(model.policy.limit) || !model.compatibility.result.canApply || model.controller.isBusy || model.topUp.hasPendingSession }
    private var managed: Bool { model.controller.isManaged && !model.hasPendingLimit }
    var body: some View {
        SettingsPage(section: .charging) {
            ReferenceCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(model.percentageText).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(model.actualStateText).foregroundStyle(.secondary)
                        Spacer()
                        StatusPill(text: managed ? "상한 관리 중" : "제어 미적용", tint: managed ? .green : .secondary)
                    }
                    LimitBar(percentage: model.monitor.snapshot?.percentage, limit: model.appliedLimit)
                    Text(model.chargeBehaviorText ?? model.policyStatusText).font(.caption).foregroundStyle(.secondary)
                }
            }
            SettingsGroup(title: "충전 상한", footer: "macOS 네이티브 상한은 80~100%를 5% 간격으로 지원합니다. 값을 고른 뒤 적용하세요. 팝오버에서는 −/+ 또는 화살표 키로 바꾸면 자동 적용됩니다.") {
                SettingsRow(icon: "battery.75percent", title: "상한 \(model.policy.limit)%",
                            detail: "시스템 등록 \(model.nativeLimitText)", tint: .green) { EmptyView() }
                Picker("충전 상한", selection: Binding(get: { model.policy.limit }, set: { model.setLimit($0) })) {
                    ForEach([80, 85, 90, 95, 100], id: \.self) { Text("\($0)%").tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().padding(.leading, 40).padding(.bottom, 8)
                .disabled(model.isPreparingRemoval || model.controller.isBusy || model.topUp.hasPendingSession)
                RowDivider()
                HStack(spacing: 10) {
                    Button(model.requiresSystemSettingTakeover ? "인계 및 적용" : "상한 적용") {
                        Task { await model.applyLimit(takeOverSystemSetting: model.requiresSystemSettingTakeover) }
                    }.buttonStyle(.borderedProminent).disabled(blocked)
                    Button("제어 해제") { Task { await model.setEnabled(false) } }
                        .buttonStyle(.bordered).disabled(blocked || !model.controller.hasRecoveryRecord)
                    if model.controller.isBusy { ProgressView().controlSize(.small) }
                    Spacer()
                    Text(model.policyStatusText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .controlSize(.small).padding(.vertical, 8).padding(.leading, 40)
                if let error = model.controller.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.orange).padding(.leading, 40).padding(.bottom, 6)
                }
            }
            SettingsGroup(title: "상태") {
                SettingsRow(icon: "checkmark.shield", title: "충돌 확인",
                            detail: model.compatibility.result.competingApps.isEmpty ? nil : model.compatibility.result.summary,
                            tint: model.compatibility.result.canApply ? .green : .orange,
                            value: model.compatibility.result.canApply ? "적용 가능" : "차단됨")
                RowDivider()
                SettingsRow(icon: "clock.arrow.circlepath", title: "마지막 설정 확인", tint: .blue, value: model.controlReadText)
                RowDivider()
                SettingsRow(icon: "powerplug", title: "전원 어댑터", tint: .blue,
                            value: model.monitor.snapshot?.adapterConnected.map { $0 ? "연결됨" : "분리됨" } ?? "N/A")
            }
            SettingsGroup(title: "더 보기") {
                SettingsRow(icon: "switch.2", title: "확장 기능", detail: "Top Up · 온도 알림 · 충전 중 잠자기 방지", tint: .orange) {
                    Button("열기") { openFeatures() }.controlSize(.small)
                }
            }
        }
    }
}
