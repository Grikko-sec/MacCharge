import SwiftUI
import UniformTypeIdentifiers

struct ReferenceDashboard: View {
    @ObservedObject var model: BatteryViewModel
    var openDetails: () -> Void
    @State private var historyMinutes = 30
    @State private var showResetConfirmation = false
    @State private var exportMessage: String?
    private var sample: BatterySnapshot? { model.monitor.snapshot }
    private var history: [BatterySessionSample] { model.telemetry.samples(inLast: historyMinutes) }
    private var summary: SessionSummary { SessionSummary(samples: history) }
    private func value(_ number: Double?, unit: String, digits: Int = 1) -> String {
        guard let number, number.isFinite else { return "N/A" }
        return String(format: "%.*f %@", digits, number, unit)
    }
    private var controlStatus: String {
        if model.controller.isBusy { return "설정 확인 중" }
        if model.discharge.hasPendingSession { return "방전·복원 확인" }
        if model.topUp.hasPendingSession { return "Top Up" }
        if model.hasPendingLimit { return "상한 변경 대기" }
        return model.controller.isManaged ? "상한 관리 중" : "제어 미적용"
    }
    private var statusTint: Color { model.controller.isManaged && !model.hasPendingLimit ? .green : .secondary }
    private var notices: [String] {
        ([model.statusMessage, model.controller.errorMessage].compactMap { $0 } +
            model.compatibility.result.diagnostics + model.warnings).reduce(into: []) { result, message in
                if !result.contains(message) { result.append(message) }
            }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                overview
                HStack(spacing: 12) {
                    metric("배터리 온도", icon: "thermometer.medium", tint: .orange,
                        value: value(sample?.temperatureCelsius, unit: "°C"), detail: "현재 측정값")
                    metric("시스템 부하", icon: "bolt.fill", tint: .purple,
                        value: value(sample?.systemLoadWatts, unit: "W"), detail: "Mac 전체 소비 전력")
                    metric("배터리 건강", icon: "heart.fill", tint: .teal,
                        value: value(sample?.capacityHealthPercentage, unit: "%"),
                        detail: "설계 대비 최대 용량 · \(sample?.cycleCount.map { "\($0) 사이클" } ?? "사이클 N/A")")
                }
                ForEach(notices, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                sessionToolbar
                chart("잔량 추이", icon: "battery.100percent", key: \.percentage, color: .green,
                    hint: "요청 \(model.policy.limit)% · 구간 \(value(summary.minimumPercentage, unit: "%", digits: 0)) – \(value(summary.maximumPercentage, unit: "%", digits: 0))",
                    height: 82, range: 0...100, limit: Double(model.policy.limit))
                HStack(spacing: 12) {
                    chart("온도 변화", icon: "thermometer.medium", key: \.temperature, color: .orange,
                        hint: "평균 \(value(summary.averageTemperature, unit: "°C"))", height: 56)
                    chart("시스템 부하", icon: "bolt.fill", key: \.systemPower, color: .purple,
                        hint: "평균 \(value(summary.averageSystemPower, unit: "W"))", height: 56)
                }
                footer
                if let exportMessage { Text(exportMessage).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            }.padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 16)
        }
        .background {
            if PowerTrace.enabled {
                PowerTraceView(surface: "dashboard", snapshot: sample, dischargePhase: model.discharge.phase)
            }
        }
        .confirmationDialog("현재 메모리의 세션 데이터를 지울까요?", isPresented: $showResetConfirmation) {
            Button("세션 초기화", role: .destructive) { model.telemetry.reset(); exportMessage = nil }
        } message: { Text("저장해 둔 내보내기 파일과 충전 설정은 유지됩니다. 다음 정상 수집부터 새 세션을 시작합니다.") }
    }
    private var header: some View {
        HStack(spacing: 10) {
            Text("배터리 현황").font(.system(size: 19, weight: .semibold))
            Spacer()
            Text(controlStatus).font(.system(size: 11, weight: .medium)).foregroundStyle(statusTint)
                .padding(.horizontal, 9).padding(.vertical, 5).background(statusTint.opacity(0.10), in: Capsule())
            Button { Task { await model.refreshAll() } } label: { Image(systemName: "arrow.clockwise") }
                .controlSize(.small).disabled(model.controller.isBusy || model.isPreparingRemoval)
                .help("배터리와 충전 설정 새로 고침").accessibilityLabel("전체 새로 고침")
        }
    }
    private var overview: some View {
        ReferenceCard {
            HStack(spacing: 18) {
                HStack(spacing: 10) {
                    Image(systemName: model.batterySymbol).font(.system(size: 25)).foregroundStyle(model.isStale ? Color.secondary : .green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.percentageText).font(.system(size: 36, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(model.actualStateText).font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(minWidth: 142, alignment: .leading)
                Divider().frame(height: 48)
                VStack(spacing: 8) {
                    detailRow("요청 상한", text: "\(model.policy.limit)%")
                    detailRow("시스템 등록", text: model.nativeLimitText)
                }.frame(maxWidth: .infinity)
                Divider().frame(height: 48)
                VStack(alignment: .leading, spacing: 8) {
                    Label(sample?.adapterConnected.map { $0 ? "어댑터 연결" : "배터리 사용" } ?? "전원 확인 중",
                          systemImage: sample?.adapterConnected == true ? "powerplug.fill" : "battery.50percent")
                        .font(.system(size: 12, weight: .medium))
                    Text("배터리 전력 \(value(sample?.batteryPowerWatts, unit: "W"))")
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }.frame(minWidth: 136, alignment: .leading)
            }.padding(.vertical, 2)
        }
    }
    private func metric(_ title: String, icon: String, tint: Color, value: String, detail: String) -> some View {
        ReferenceCard {
            VStack(alignment: .leading, spacing: 5) {
                Label(title, systemImage: icon).font(.system(size: 11, weight: .medium)).foregroundStyle(tint)
                Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.85)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var sessionToolbar: some View {
        HStack(spacing: 12) {
            Text("세션 추이").font(.system(size: 13, weight: .semibold))
            Spacer()
            Picker("그래프 범위", selection: $historyMinutes) {
                ForEach([5, 15, 30], id: \.self) { Text("\($0)분").tag($0) }
            }.pickerStyle(.segmented).frame(width: 174).labelsHidden().accessibilityLabel("그래프 범위")
            Menu {
                Button("선택 범위 CSV…") {
                    ReportSaver.save(SessionExport.csv(history), filename: "MacCharge-session.csv", type: .commaSeparatedText) { exportMessage = $0 }
                }.disabled(history.isEmpty)
                Button("현재 진단 보고서…") {
                    ReportSaver.save(model.diagnosticReport, filename: "MacCharge-diagnostics.txt", type: .plainText) { exportMessage = $0 }
                }
                Divider()
                Button("세션 초기화…") { showResetConfirmation = true }.disabled(model.telemetry.samples.isEmpty)
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).frame(width: 28).help("내보내기 및 세션 관리").accessibilityLabel("세션 관리")
        }.padding(.top, 2)
    }
    private func chart(_ title: String, icon: String, key: KeyPath<BatterySessionSample, Double?>,
                       color: Color, hint: String, height: CGFloat, range: ClosedRange<Double>? = nil, limit: Double? = nil) -> some View {
        ReferenceCard {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Label(title, systemImage: icon).font(.system(size: 11, weight: .semibold))
                    Spacer(minLength: 4)
                    Text(hint).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                ReferenceSessionChart(samples: history, value: key, tint: color, fixedRange: range, limit: limit,
                    height: height, decorated: false, showsScale: true)
            }
        }
    }
    private var footer: some View {
        HStack(spacing: 8) {
            Text("\(history.first?.timestamp.formatted(date: .omitted, time: .shortened) ?? "수집 대기") – \(history.last?.timestamp.formatted(date: .omitted, time: .shortened) ?? "현재") · \(summary.sampleCount)개")
                .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("배터리 상세 정보") { openDetails() }.buttonStyle(.borderless).font(.caption)
        }
    }
    private func detailRow(_ title: String, text: String) -> some View {
        HStack(spacing: 12) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(text).fontWeight(.medium).monospacedDigit()
        }.font(.system(size: 11))
    }
}
