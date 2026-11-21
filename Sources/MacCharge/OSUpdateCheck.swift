import Foundation
import UserNotifications

/// After a macOS update, private PowerUI may stop working or the update may reset
/// the native limit. Ownership rules forbid silently rewriting it, so only tell the user.
enum OSUpdateCheck {
    enum Finding: Equatable {
        case controlUnavailable
        case limitChanged(expected: Int)

        var title: String {
            switch self {
            case .controlUnavailable: "MacCharge 충전 제어를 사용할 수 없습니다"
            case .limitChanged: "macOS 업데이트 후 충전 제한이 바뀌었습니다"
            }
        }
        var body: String {
            switch self {
            case .controlUnavailable:
                "이 macOS 버전에서 충전 제어를 확인하지 못했습니다. 시스템 설정 > 배터리에서 충전 제한을 직접 켜 두고, MacCharge 업데이트가 필요합니다."
            case .limitChanged(let expected):
                "MacCharge가 설정한 \(expected)% 제한과 현재 설정이 다릅니다. MacCharge에서 다시 적용하세요."
            }
        }
    }

    static var currentOSVersion: String { ProcessInfo.processInfo.operatingSystemVersionString }

    /// `configuration` is the controller's last successful native read: it stays nil
    /// when PowerUI is missing, changed, or unsupported. Only a limit MacCharge
    /// applied itself is compared; nothing is inferred otherwise.
    static func evaluate(configuration: NativeChargeConfiguration?, session: ChargeControlSession?) -> Finding? {
        guard configuration != nil else { return .controlUnavailable }
        guard let session, !session.needsRecovery, configuration != session.expected else { return nil }
        return .limitChanged(expected: session.expected.limit)
    }

    static func notify(_ finding: Finding) {
        SystemNotification.post(id: "MacCharge.osUpdateCheck", title: finding.title, body: finding.body)
    }
}

/// macOS banner delivery; asks for permission on first use. Without it, the
/// popover warnings remain the only signal.
enum SystemNotification {
    static func post(id: String, title: String, body: String) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }
}
