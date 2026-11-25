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
    private var blocked: Bool { model.isPreparingRemoval || ![80, 85, 90, 95, 100].contains(model.policy.limit) || !model.compatibility.result.canApply || model.controller.isBusy || model.topUp.hasPendingSession || model.discharge.hasPendingSession }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    Image(systemName: "battery.75percent").frame(width: 19)
                    Text("충전 제한").fontWeight(.semibold)
                    ReferenceHelp(text: "지원 상한은 80~100%의 5% 간격입니다. 값을 입력한 뒤 적용하거나 Enter를 누르세요.")
                    Spacer()
                    TextField("", value: Binding(get: { model.policy.limit }, set: { model.setLimit($0) }), format: .number)
                        .textFieldStyle(.roundedBorder).font(.system(size: 14, weight: .bold)).multilineTextAlignment(.center)
                        .frame(width: 46).disabled(model.isPreparingRemoval || model.controller.isBusy || model.topUp.hasPendingSession || model.discharge.hasPendingSession)
                        .onSubmit { if !blocked { Task { await model.applyLimit(takeOverSystemSetting: model.requiresSystemSettingTakeover) } } }
                    Text("%").fontWeight(.semibold)
                }.font(.system(size: 14))
                ReferenceCard {
                    VStack(alignment: .leading, spacing: 10) {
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
                    }
                }
            }.padding(16).padding(.top, 14)
        }
    }
}
