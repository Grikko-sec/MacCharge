import Combine
import Foundation
import ServiceManagement

@MainActor
final class LoginService: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var requiresApproval = false
    @Published private(set) var errorMessage: String?
    var isAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    func refresh() {
        enabled = SMAppService.mainApp.status == .enabled
        requiresApproval = SMAppService.mainApp.status == .requiresApproval
    }
    func setEnabled(_ value: Bool) {
        guard isAppBundle else {
            errorMessage = "로그인 자동 실행은 MacCharge.app에서 설정하세요."
            return
        }
        do {
            if value { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            errorMessage = nil
        } catch { errorMessage = "로그인 자동 실행 설정 실패: \(error.localizedDescription)" }
        refresh()
    }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
