import AppKit
import SwiftUI

/// Commands are displayed for review and copied only on explicit selection.
/// This view never launches a shell, requests privileges, or changes an app.
struct DischargeSetupPlan: Equatable {
    let scriptURL: URL
    let appURL: URL
    var installCommand: String {
        "sudo /usr/bin/python3 \(Self.quote(scriptURL.path)) install --app \(Self.quote(appURL.path))"
    }
    var updateCommand: String {
        "sudo /usr/bin/python3 \(Self.quote(scriptURL.path)) update --app \(Self.quote(appURL.path))"
    }
    var repairCommand: String { "sudo /usr/bin/python3 \(Self.quote(scriptURL.path)) repair" }
    var removeCommand: String { "sudo /usr/bin/python3 \(Self.quote(scriptURL.path)) remove" }
    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    static var bundled: DischargeSetupPlan? {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app", let resources = Bundle.main.resourceURL else { return nil }
        let script = resources.appendingPathComponent("HelperInstallation/discharge-helper.py")
        guard FileManager.default.fileExists(atPath: script.path) else { return nil }
        return DischargeSetupPlan(scriptURL: script, appURL: app)
    }
}

struct DischargeSetupView: View {
    @ObservedObject var service: DischargeService
    @Environment(\.dismiss) private var dismiss
    @State private var reviewed = false
    @State private var copied: String?
    private let plan = DischargeSetupPlan.bundled

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("방전 Helper 설정", systemImage: "bolt.shield").font(.title2.bold())
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label(service.statusText, systemImage: service.helperInstalled ? "checkmark.shield" : "info.circle")
                    Text("방전에는 별도 관리자 설치와 3초 호환성 시험이 필요합니다. 설치만으로 방전을 시작하지 않습니다.")
                        .foregroundStyle(.secondary)
                    GroupBox("설치 전 확인") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("1. 이 개발 빌드는 실제 방전과 관리자 연결 검증 전입니다.")
                            Text("2. 충전 제어를 사용했다면 각 앱에서 전원·충전 설정을 먼저 복원하세요.")
                            Text("3. 설치를 결정한 경우 MacCharge와 다른 충전 관리 앱을 직접 종료하세요. 설치 프로그램은 앱을 종료하지 않습니다.")
                            Text("4. 검토한 설치 명령을 터미널에서 직접 실행하세요. 관리자 암호는 macOS에서 입력합니다.")
                            Text("5. MacCharge를 다시 열어 상태를 확인하고, 80~95% 상한 적용 후 호환성 시험을 직접 선택하세요.")
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                    GroupBox("시스템에 추가되는 항목") {
                        VStack(alignment: .leading, spacing: 8) {
                            path("/Library/PrivilegedHelperTools/com.maccharge.discharge", detail: "방전과 전원 복원을 담당하는 Helper")
                            path("/Library/LaunchDaemons/com.maccharge.discharge.plist", detail: "Helper 연결 및 재시작 등록")
                            path("/Library/Application Support/MacCharge/Discharge", detail: "허용 계정·앱 식별 정보와 복원 기록")
                            Text("설치된 Helper는 승인 계정과 해당 앱 빌드만 허용합니다. 앱 업데이트 후에는 Helper 업데이트 명령으로 허용 빌드를 갱신하세요.")
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                    if let plan {
                        Toggle("설치 변경 사항과 복원 절차를 확인했습니다", isOn: $reviewed)
                            .toggleStyle(.checkbox)
                        command("설치 명령", text: plan.installCommand, enabled: reviewed && !service.helperInstalled)
                        GroupBox("업데이트와 설치 실패 복구") {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("업데이트는 이전 Helper와 허용 설정을 보관한 뒤 새 빌드로 전환합니다. 실패하면 이전 상태로 되돌립니다.")
                                command("업데이트 명령", text: plan.updateCommand, enabled: reviewed && service.helperInstalled)
                                Text("설치 중 종료되었거나 복구가 필요하다는 메시지가 나오면 복구 명령을 실행하세요. 이전 상태로 되돌리거나 완료된 설치의 정리를 마칩니다. 방전 복원 기록이 남아 있으면 삭제하지 않고 복구를 보류합니다.")
                                command("설치 복구 명령", text: plan.repairCommand, enabled: reviewed)
                                Text("복구 후에는 MacCharge에서 상태를 다시 확인하세요. 이전 빌드로 돌아간 경우 현재 앱에 맞게 Helper를 다시 업데이트해야 할 수 있습니다.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.padding(6)
                        }
                        GroupBox("Helper 제거") {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("MacCharge의 ‘충전 설정 복원 및 제거 준비’를 먼저 실행하고 정상 종료하세요. 복원 기록이 남아 있으면 제거가 거부됩니다.")
                                command("제거 명령", text: plan.removeCommand, enabled: reviewed && service.helperInstalled)
                                Text("제거 명령을 실행할 때까지 이 앱 파일을 보관하세요.").font(.caption).foregroundStyle(.secondary)
                            }.padding(6)
                        }
                    } else {
                        Text("패키지된 MacCharge.app에서 설치 명령을 확인할 수 있습니다. 개발 실행에서는 프로젝트의 Documentation/DISCHARGE_HELPER.md를 참조하세요.")
                            .foregroundStyle(.secondary)
                    }
                    if let copied { Text(copied).font(.caption).foregroundStyle(.secondary).accessibilityAddTraits(.updatesFrequently) }
                    if service.helperInstalled {
                        Button("Helper 상태 다시 확인") { Task { await service.refresh() } }.disabled(service.isBusy)
                    }
                    if let error = service.errorMessage { Text(error).foregroundStyle(.orange) }
                }.font(.callout).padding(.trailing, 8)
            }
        }.padding(22).frame(width: 640, height: 620)
    }
    private func path(_ value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }
    private func command(_ title: String, text: String, enabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                Button("명령 복사") {
                    NSPasteboard.general.clearContents()
                    let success = NSPasteboard.general.setString(text, forType: .string)
                    copied = success ? "\(title)을 복사했습니다. 실행하려면 터미널에 붙여 넣으세요." : "명령을 복사하지 못했습니다."
                }.disabled(!enabled)
            }
            Text(text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}
