import Foundation

/// One set of prerequisites drives both the action gate and its visible reason.
/// A read-only readiness calculation never installs a helper or takes ownership.
struct DischargeReadiness: Equatable {
    let blocker: String?
    var canStart: Bool { blocker == nil }

    init(helperInstalled: Bool, installationPending: Bool = false, requiresHelperUpdate: Bool = false, pendingSession: Bool, controllerBusy: Bool,
         compatible: Bool, managed: Bool, topUpPending: Bool, policy: ChargePolicy,
         configuration: NativeChargeConfiguration?, snapshot: BatterySnapshot?,
         status: MonitorStatus, now: Date) {
        if pendingSession {
            blocker = "진행 중인 방전 또는 전원 복원을 먼저 완료하세요."
        } else if installationPending {
            blocker = "Helper 설치·업데이트 복구를 먼저 완료하세요. 설치·복원 안내에서 복구 절차를 확인할 수 있습니다."
        } else if requiresHelperUpdate {
            blocker = "설치된 Helper 업데이트가 필요합니다. 기존 전원 복원은 상태 확인·중단으로 진행하세요."
        } else if !helperInstalled {
            blocker = "방전 Helper를 설치한 뒤 상태를 확인하세요."
        } else if !compatible {
            blocker = "다른 충전 관리 앱이 실행 중이거나 네이티브 제어를 사용할 수 없습니다."
        } else if controllerBusy {
            blocker = "충전 설정 변경이 끝난 뒤 시작할 수 있습니다."
        } else if topUpPending {
            blocker = "Top Up을 종료하고 원래 충전 상한을 복원하세요."
        } else if ![80, 85, 90, 95].contains(policy.limit) {
            blocker = "방전 목표는 80·85·90·95% 중에서 선택하세요."
        } else if !managed || !policy.isEnabled || configuration != NativeChargeConfiguration(enabled: true, limit: policy.limit) {
            blocker = "선택한 상한을 MacCharge에서 먼저 적용하세요."
        } else if status != .current || snapshot == nil {
            blocker = "최신 배터리 정보가 필요합니다."
        } else if let snapshot {
            let age = now.timeIntervalSince(snapshot.timestamp)
            if !age.isFinite || age < 0 || age > 10 {
                blocker = "배터리 정보가 오래되었거나 시각을 확인할 수 없습니다. 새로 고침하세요."
            } else if snapshot.adapterConnected != true {
                blocker = "시작하려면 전원 어댑터를 연결하세요."
            } else if let percentage = snapshot.percentage, (0...100).contains(percentage) {
                blocker = percentage > policy.limit ? nil : "현재 잔량이 목표 이하이므로 방전할 필요가 없습니다."
            } else {
                blocker = "현재 배터리 잔량을 확인할 수 없습니다."
            }
        } else {
            blocker = "최신 배터리 정보가 필요합니다."
        }
    }
}
