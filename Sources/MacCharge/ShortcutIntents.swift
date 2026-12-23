import AppIntents

/// The native grid macOS accepts (80–100% in 5% steps).
enum ChargeLimitOption: Int, AppEnum {
    case limit80 = 80, limit85 = 85, limit90 = 90, limit95 = 95, limit100 = 100
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "충전 상한"
    static let caseDisplayRepresentations: [ChargeLimitOption: DisplayRepresentation] = [
        .limit80: "80%", .limit85: "85%", .limit90: "90%", .limit95: "95%", .limit100: "100% (제한 없음)",
    ]
}

/// Shortcuts / Spotlight action. Runs inside the running app and applies through
/// the same controller as the popover, including its read-back verification.
struct SetChargeLimitIntent: AppIntent {
    static let title: LocalizedStringResource = "충전 상한 설정"
    static let description = IntentDescription("MacCharge 충전 상한을 바꾸고 macOS에 등록된 값을 다시 읽어 확인합니다.")
    @Parameter(title: "상한") var limit: ChargeLimitOption
    static var parameterSummary: some ParameterSummary { Summary("충전 상한을 \(\.$limit)로 설정") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let model = AppDelegate.model else { throw ShortcutFailure(message: "MacCharge가 실행 중이 아닙니다.") }
        if let message = await model.applyLimitFromShortcut(limit.rawValue) { throw ShortcutFailure(message: message) }
        return .result(dialog: "충전 상한을 \(limit.rawValue)%로 적용했습니다.")
    }
}

struct ShortcutFailure: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

struct MacChargeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SetChargeLimitIntent(),
                    phrases: ["\(.applicationName) 충전 상한 설정", "\(.applicationName) 충전 상한 \(\.$limit)"],
                    shortTitle: "충전 상한 설정", systemImageName: "battery.75percent")
    }
}
