import SwiftUI

struct ChargeLimitPresets: View {
    let selected: Int
    let onSelect: (Int) -> Void
    var body: some View {
        HStack(spacing: 6) {
            ForEach([80, 85, 90, 95, 100], id: \.self) { limit in
                Button("\(limit)%") { onSelect(limit) }
                    .buttonStyle(.bordered)
                    .tint(selected == limit ? .accentColor : .secondary)
                    .accessibilityLabel("충전 상한 \(limit)% 선택 · 적용 버튼으로 등록")
            }
        }
    }
}

struct ChargeFeaturesView: View {
    @ObservedObject var viewModel: BatteryViewModel
    var body: some View {
        Form {
            Section("Top Up · 시험 기능") {
                Label(viewModel.topUp.statusText, systemImage: "bolt.badge.clock")
                Text("100% 상한으로 한 번 전환합니다. 전원 연결 중에는 유지하고, 앱 실행 중 케이블을 분리하면 이전 상한으로 복원합니다. 배터리를 강제로 방전하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("시험 기능 · 완충 후 전원 분리까지의 전체 동작은 실기기 검증이 더 필요합니다.")
                    .font(.caption).foregroundStyle(.orange)
                if viewModel.topUp.session != nil {
                    Button("Top Up 종료 · 원래 상한 복원") { Task { await viewModel.cancelTopUp() } }
                        .disabled(viewModel.isPreparingRemoval || viewModel.topUp.isBusy || viewModel.controller.isBusy || !viewModel.compatibility.result.canApply)
                } else {
                    Button("100% Top Up 시작") { Task { await viewModel.startTopUp() } }
                        .disabled(viewModel.isPreparingRemoval || !viewModel.topUp.canStart(policy: viewModel.policy, snapshot: viewModel.monitor.snapshot,
                            status: viewModel.monitor.status) || !viewModel.compatibility.result.canApply || viewModel.discharge.hasPendingSession)
                }
                if !viewModel.controller.isManaged && !viewModel.topUp.hasPendingSession {
                    Text("전원을 연결하고 충전 제어에서 80~95% 상한을 먼저 적용하세요.").font(.caption).foregroundStyle(.secondary)
                }
                if let error = viewModel.topUp.errorMessage { Text(error).font(.caption).foregroundStyle(.orange) }
                if viewModel.preferences.hasCorruptTopUpRecord {
                    Button("충전 설정 복원") { Task { await viewModel.restoreChargeSettings() } }
                        .disabled(viewModel.controller.isBusy)
                }
            }
            Section("온도 알림") {
                Toggle("설정 온도 이상이면 앱에 알림 표시", isOn: Binding(
                    get: { viewModel.preferences.temperatureWarningEnabled },
                    set: { viewModel.preferences.setTemperatureWarning(enabled: $0,
                        threshold: viewModel.preferences.temperatureWarningThreshold) }))
                Stepper(value: Binding(get: { viewModel.preferences.temperatureWarningThreshold },
                    set: { viewModel.preferences.setTemperatureWarning(enabled: viewModel.preferences.temperatureWarningEnabled,
                        threshold: $0) }), in: 30...50, step: 1) {
                    LabeledContent("알림 기준", value: String(format: "%.0f°C", viewModel.preferences.temperatureWarningThreshold))
                }
                LabeledContent("현재 온도", value: viewModel.monitor.snapshot?.temperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "N/A")
                Text("온도 알림은 화면 안내 기능입니다. 충전을 자동 중단하는 Heat Protection은 현재 제어 경로에서 지원하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("잠자기 동작") {
                Toggle("목표 잔량까지 유휴 잠자기 방지", isOn: Binding(
                    get: { viewModel.preferences.keepAwakeUntilLimit },
                    set: { viewModel.preferences.setKeepAwakeUntilLimit($0) }))
                LabeledContent("현재 동작", value: viewModel.sleepPrevention.isActive ? "충전 중 · 유휴 잠자기 방지" : "대기")
                Text("전원 연결·실제 충전 중·목표 잔량 미만일 때만 동작합니다. 목표 도달, 전원 분리, 조회 오류, 앱 종료 시 해제합니다. 덮개 닫기·사용자 잠자기·디스플레이 잠자기를 막지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = viewModel.sleepPrevention.errorMessage { Text(error).font(.caption).foregroundStyle(.orange) }
            }
            Section("추가 제어 지원 확인") {
                feature("Sailing Mode", reason: "충전 재개 하한 및 임의 잔량에서의 중단 제어 미검증")
                feature("Calibration", reason: "어댑터 연결 중 강제 방전 제어 미검증")
                feature("Heat Protection", reason: "80% 아래에서도 충전을 중단할 수 있는 제어 미검증")
                feature("방전 / 자동 방전", reason: "전용 Helper·복원 엔진 구현. 설치와 실제 제어 시험 대기 · 충전 제어 화면 참조")
                feature("MagSafe LED", reason: "지원 장치 및 LED 제어 인터페이스 미검증")
                feature("잠자기·종료 시 충전 중단", reason: "임의 잔량에서의 충전 중단 제어 미검증")
                Text("미검증 제어는 비활성화합니다. 미검증 SMC 명령은 실행하지 않습니다. 방전 Helper 설치는 별도 관리자 승인 대상입니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).toggleStyle(ChargeSwitchStyle(showsLabel: true))
    }
    private func feature(_ title: String, reason: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Label("현재 경로 미지원", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
            }
            Text(reason).font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 3)
    }
}
