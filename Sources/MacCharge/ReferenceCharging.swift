import AppKit
import SwiftUI

struct ReferenceHelp: View {
    let text: String
    @State private var open = false
    var body: some View {
        Button { open.toggle() } label: { Image(systemName: "questionmark.circle").font(.system(size: 14)) }
            .buttonStyle(.plain).foregroundStyle(.secondary).focusEffectDisabled()
            .popover(isPresented: $open) { Text(text).font(.callout).padding(14).frame(width: 260) }
            .accessibilityLabel("도움말 · \(text)")
    }
}
struct ReferenceCharging: View {
    @ObservedObject var model: BatteryViewModel
    var openFeatures: () -> Void
    @State private var showDischargeSetup = false
    private var blocked: Bool { model.isPreparingRemoval || ![80, 85, 90, 95, 100].contains(model.policy.limit) || !model.compatibility.result.canApply || model.controller.isBusy || model.topUp.hasPendingSession || model.discharge.hasPendingSession }
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(spacing: 8) {
                    Image(systemName: "battery.25percent").frame(width: 19)
                    Text("충전 제한:").fontWeight(.semibold)
                    ReferenceHelp(text: "지원 상한은 80~100%의 5% 간격입니다. 값을 선택한 뒤 적용하거나 Enter를 누르세요.")
                    Spacer()
                    TextField("", value: Binding(get: { model.policy.limit }, set: { model.setLimit($0) }), format: .number)
                        .textFieldStyle(.roundedBorder).font(.system(size: 14, weight: .bold)).multilineTextAlignment(.center)
                        .frame(width: 46).disabled(model.isPreparingRemoval || model.controller.isBusy || model.topUp.hasPendingSession || model.discharge.hasPendingSession)
                        .onSubmit { if !blocked { Task { await model.applyLimit(takeOverSystemSetting: model.requiresSystemSettingTakeover) } } }
                    Text("%").fontWeight(.semibold)
                }.font(.system(size: 14))
                controlRow("80% 미만의 충전 제한 허용", icon: "exclamationmark.triangle",
                    help: "이 Mac의 네이티브 지원 목록은 80·85·90·95·100%입니다. 낮은 상한은 제어 검증 전 비활성화합니다.") {
                    Toggle("80% 미만의 충전 제한 허용", isOn: .constant(false)).labelsHidden().disabled(true)
                }
                controlRow("자동 방전", icon: "bolt.badge.a",
                    help: "어댑터 연결 중 목표 상한까지 방전합니다. 별도 Helper 설치 후 3초 제어·복원 시험을 통과해야 시작할 수 있습니다. 아직 이 Mac에서 실제 쓰기 시험을 하지 않았습니다.") {
                    Toggle("자동 방전", isOn: Binding(get: { model.preferences.autoDischargeEnabled },
                        set: { model.setAutoDischargeEnabled($0) })).labelsHidden()
                        .disabled(!model.discharge.hardwareVerified && !model.preferences.autoDischargeEnabled)
                }
                ReferenceCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(model.discharge.statusText).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("설치·복원 안내…") { showDischargeSetup = true }.controlSize(.small)
                        }
                        if let reason = model.dischargeReadiness.blocker, !model.discharge.hasPendingSession {
                            Text(reason).font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            Button("3초 호환성 시험") { Task { await model.startDischarge(trial: true) } }
                                .disabled(!model.canStartDischarge)
                            Button(model.discharge.hasPendingSession ? "방전 중단" : "목표까지 방전") {
                                Task {
                                    if model.discharge.hasPendingSession {
                                        model.preferences.setAutoDischargeEnabled(false)
                                        await model.discharge.stop()
                                    } else { await model.startDischarge(trial: false) }
                                }
                            }.disabled(!model.discharge.hasPendingSession && (!model.canStartDischarge || !model.discharge.hardwareVerified))
                            Spacer()
                            if model.discharge.helperInstalled {
                                Button("상태 확인") { Task { await model.discharge.refresh() } }.disabled(model.discharge.isBusy)
                            }
                        }.controlSize(.small)
                        if let error = model.discharge.errorMessage { Text(error).font(.caption).foregroundStyle(.orange) }
                    }
                }
                controlRow("항해 모드", icon: "paperplane.fill", help: "충전 중단과 재개 하한 제어를 검증하기 전에는 활성화하지 않습니다.") {
                    Toggle("항해 모드", isOn: .constant(false)).labelsHidden().disabled(true)
                }
                ReferenceCard { Text("항해 모드 비활성화됨").font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 24) }
                controlRow("과열 방지 모드", icon: "flame", help: "온도 알림과 실제 충전 중단은 별개입니다. 임의 잔량에서의 충전 중단 제어 검증이 필요합니다.") {
                    Toggle("과열 방지 모드", isOn: .constant(false)).labelsHidden().disabled(true)
                }.padding(.top, 10)
                ReferenceCard {
                    Text("과열 방지 모드 비활성화됨.  현재 온도: \(model.monitor.snapshot?.temperatureCelsius.map { String(format: "%.1f°C", $0) } ?? "N/A")")
                        .font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 24)
                }
                HStack(spacing: 8) {
                    Image(systemName: "slider.vertical.3").frame(width: 19)
                    Text("교정 모드").fontWeight(.semibold)
                    ReferenceHelp(text: "충전·강제 방전·복귀의 전체 제어를 검증하기 전에는 교정을 시작하지 않습니다.")
                    Spacer()
                    Button {} label: { Label("교정 시작", systemImage: "play").frame(width: 145) }
                        .buttonStyle(.bordered).clipShape(Capsule()).disabled(true)
                }.font(.system(size: 14)).padding(.top, 12)
                ReferenceCard {
                    HStack(alignment: .center, spacing: 8) {
                        step("battery-100-tahoe", "100%까지 충전")
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        step("battery-15-tahoe", "방전 최대 10%")
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        step("battery-100-tahoe", "100%까지 충전")
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        step("battery-pause-tahoe", "보류")
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        step("battery-limit-tahoe", "방전 다음 \(model.policy.limit)%")
                    }
                }
                HStack { Spacer(); Text("마지막 교정: -").font(.caption).foregroundStyle(.secondary) }
                Divider().padding(.top, 8)
                HStack(spacing: 10) {
                    Button(model.requiresSystemSettingTakeover ? "인계 및 적용" : "상한 적용") {
                        Task { await model.applyLimit(takeOverSystemSetting: model.requiresSystemSettingTakeover) }
                    }.disabled(blocked)
                    Button("제어 해제") { Task { await model.setEnabled(false) } }
                        .disabled(blocked || !model.controller.hasRecoveryRecord)
                    Spacer()
                    Button("확장 설정…") { openFeatures() }
                }.buttonStyle(.bordered).controlSize(.small)
                HStack {
                    Text(model.policyStatusText)
                    Spacer()
                    Text("마지막 확인: \(model.nativeLimitText)")
                }.font(.caption).foregroundStyle(.secondary)
                if let error = model.controller.errorMessage { Text(error).font(.caption).foregroundStyle(.orange) }
                if !model.compatibility.result.competingApps.isEmpty {
                    Text(model.compatibility.result.summary).font(.caption).foregroundStyle(.orange)
                }
                Text("방전은 Helper 설치·실제 시험이 필요합니다. 항해·과열 방지·교정은 아직 미지원입니다.")
                    .font(.caption2).foregroundStyle(.secondary)
            }.padding(16).padding(.top, 14)
        }
        .sheet(isPresented: $showDischargeSetup) { DischargeSetupView(service: model.discharge) }
    }
    private func controlRow<Control: View>(_ title: String, icon: String, help: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 19)
            Text(title).font(.system(size: 14, weight: .semibold))
            ReferenceHelp(text: help)
            Spacer()
            control().toggleStyle(ChargeSwitchStyle()).controlSize(.large).tint(.blue)
        }.frame(minHeight: 24)
    }
    private func step(_ name: String, _ text: String) -> some View {
        VStack(spacing: 5) {
            if let image = artwork(name) {
                Image(nsImage: image).resizable().scaledToFit().frame(height: 30)
            } else { Image(systemName: "battery.100percent").frame(height: 30) }
            Text(text).font(.system(size: 10)).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity)
    }
    private func artwork(_ name: String) -> NSImage? { AppResources.referenceImage(name) }
}
