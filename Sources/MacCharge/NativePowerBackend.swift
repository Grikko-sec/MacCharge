import Foundation

struct NativeChargeConfiguration: Codable, Equatable, Sendable {
    var supported: Bool = true
    var enabled: Bool
    var limit: Int
    var isRestorable: Bool {
        supported && [80, 85, 90, 95, 100].contains(limit) && !(enabled && limit == 100)
    }
}

protocol ChargeControlling: Sendable {
    func read() async throws -> NativeChargeConfiguration
    func write(_ configuration: NativeChargeConfiguration) async throws -> NativeChargeConfiguration
}

actor NativePowerBackend: ChargeControlling {
    private let overrideToolURL: URL?
    init(toolURL: URL? = nil) { overrideToolURL = toolURL }
    private var toolURL: URL {
        if let overrideToolURL { return overrideToolURL }
        let bundle = Bundle.main
        if bundle.bundleURL.pathExtension == "app" {
            return bundle.bundleURL.appendingPathComponent("Contents/Helpers/MacChargePower")
        }
        return URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
            .deletingLastPathComponent().appendingPathComponent("MacChargePower")
    }
    func read() async throws -> NativeChargeConfiguration { try await invoke(["status"]) }
    func write(_ configuration: NativeChargeConfiguration) async throws -> NativeChargeConfiguration {
        guard configuration.supported, !(configuration.enabled && configuration.limit == 100) else {
            throw ChargeControlError.invalidConfiguration
        }
        guard [80, 85, 90, 95, 100].contains(configuration.limit) else {
            throw ChargeControlError.unsupportedLimit
        }
        return try await invoke([configuration.enabled ? "set" : "restore-disabled", String(configuration.limit)])
    }
    private func invoke(_ arguments: [String]) async throws -> NativeChargeConfiguration {
        let output = try await SystemCommand.run(toolURL.path, arguments: arguments)
        let response = try JSONDecoder().decode(Response.self, from: Data(output.utf8))
        guard response.supported else { throw ChargeControlError.unsupportedHardware }
        guard let enabled = response.enabled, let limit = response.limit, (80...100).contains(limit) else {
            throw ChargeControlError.invalidResponse
        }
        return NativeChargeConfiguration(enabled: enabled, limit: limit)
    }
    private struct Response: Decodable {
        var supported: Bool
        var enabled: Bool?
        var limit: Int?
    }
}

enum ChargeControlError: Error, LocalizedError {
    case unsupportedHardware, unsupportedLimit, invalidResponse, invalidConfiguration, conflict(String), externalChange, verificationFailed, corruptRecovery, recoveryRequired, recoveryStorage
    var errorDescription: String? {
        switch self {
        case .recoveryStorage: "충전 복원 기록을 디스크에 저장하지 못했습니다. 제어와 제거 준비를 중단했습니다."
        case .corruptRecovery: "충전 복원 기록을 해석할 수 없습니다. 자동 제어를 차단했습니다. 시스템 배터리 설정에서 상한을 확인하세요."
        case .recoveryRequired: "이전 제어가 완료되지 않았습니다. 먼저 설정 복원을 실행하세요."
        case .unsupportedHardware: "현재 Mac에서 네이티브 충전 제어 지원을 확인하지 못했습니다."
        case .unsupportedLimit: "이 제어 경로는 80~100%를 5% 간격으로 지원합니다. 50~79%는 미지원입니다."
        case .invalidResponse: "충전 제어 응답을 해석할 수 없습니다. 적용 여부는 미확인입니다."
        case .invalidConfiguration: "유효하지 않은 충전 설정입니다. 100%는 충전 제한 해제로만 적용할 수 있습니다."
        case .conflict(let message): message
        case .externalChange: "다른 앱 또는 시스템에서 충전 설정을 변경해 제어를 중지했습니다. 다른 충전 앱을 종료한 뒤 ‘인계 및 적용’으로 제한을 다시 설정하세요."
        case .verificationFailed: "요청한 값과 시스템에서 다시 읽은 값이 다릅니다. 실제 적용을 확인할 수 없습니다."
        }
    }
}
