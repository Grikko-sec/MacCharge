import SwiftUI

extension PreferencesWindow {
    var referenceSleep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Label("수면 행동", systemImage: "moon.fill").font(.system(size: 14, weight: .bold))
                HStack {
                    Label("충전 제한 도달까지 유휴 잠자기 방지", systemImage: "moon.zzz")
                    Spacer()
                    Toggle("유휴 잠자기 방지", isOn: Binding(get: { viewModel.preferences.keepAwakeUntilLimit },
                        set: { viewModel.preferences.setKeepAwakeUntilLimit($0) })).labelsHidden()
                }.toggleStyle(ChargeSwitchStyle()).tint(.blue)
                ReferenceCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(viewModel.sleepPrevention.isActive ? "목표 잔량까지 충전 중 · 유휴 잠자기 방지" : "대기 중")
                            .font(.system(size: 13, weight: .semibold))
                        Text("전원이 연결되고 실제 충전 중일 때만 동작합니다. 덮개 닫기와 직접 선택한 잠자기는 막지 않습니다.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ReferenceCard {
                    HStack { Text("마지막 잠자기 복귀"); Spacer(); Text(viewModel.monitor.lastWake?.formatted(date: .omitted, time: .standard) ?? "N/A") }
                        .font(.caption)
                }
                SleepBlockersCard()
                if let error = viewModel.sleepPrevention.errorMessage { Text(error).font(.caption).foregroundStyle(.orange) }
            }.padding(20).padding(.top, 12).font(.system(size: 13)).toggleStyle(ChargeSwitchStyle())
        }
    }
    var referenceEnergy: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack { Label("저전력 모드", systemImage: "leaf"); Spacer(); Text(viewModel.lowPowerModeText).foregroundStyle(.secondary) }
                Text("현재 시스템 설정을 읽어 표시합니다.").font(.caption).foregroundStyle(.secondary)
                ReferenceCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("MacCharge 리소스 사용량", systemImage: "cpu").fontWeight(.semibold)
                        LabeledContent("CPU · 최근 수집 구간", value: viewModel.telemetry.resources.cpuPercentage.map { String(format: "%.1f%%", $0) } ?? "N/A")
                        LabeledContent("메모리", value: viewModel.telemetry.resources.residentBytes.map { String(format: "%.1f MiB", Double($0) / 1_048_576) } ?? "N/A")
                        LabeledContent("시스템 열부하", value: viewModel.thermalPressureText)
                    }
                }
            }.padding(20).padding(.top, 12).font(.system(size: 13))
        }
    }
    var referenceShortcuts: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("바로 가기").font(.system(size: 14, weight: .bold))
            ReferenceCard {
                VStack(spacing: 18) {
                    LabeledContent("배터리 상태 보기", value: "⌘ B")
                    LabeledContent("설정 열기", value: "⌘ ,")
                    LabeledContent("MacCharge 종료", value: "⌘ Q")
                }.font(.system(size: 13))
            }
            Button("배터리 상태 보기") { AppDelegate.showBatteryStatus() }
                .disabled(!viewModel.preferences.showMenuBarIcon)
            Text("MacCharge가 활성화되어 있을 때 사용할 수 있습니다. 배터리 상태 보기는 메뉴바 아이콘이 표시되어 있어야 합니다.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }.padding(20).padding(.top, 12)
    }
    var referencePopover: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("팝오버").font(.system(size: 14, weight: .bold))
            ReferenceCard {
                VStack(alignment: .leading, spacing: 18) {
                    Toggle("전원 흐름 표시", isOn: Binding(get: { viewModel.preferences.showPopoverPowerFlow }, set: {
                        viewModel.preferences.setPopoverDisplay(powerFlow: $0, batteryStats: viewModel.preferences.showPopoverBatteryStats)
                    }))
                    Toggle("배터리 사양 표시", isOn: Binding(get: { viewModel.preferences.showPopoverBatteryStats }, set: {
                        viewModel.preferences.setPopoverDisplay(powerFlow: viewModel.preferences.showPopoverPowerFlow, batteryStats: $0)
                    }))
                }.font(.system(size: 13)).toggleStyle(.checkbox)
            }
            Text("충전율·충전 상태·오류 안내는 항상 표시됩니다. 선택한 항목은 즉시 반영되며 자동 저장됩니다.")
                .font(.caption).foregroundStyle(.secondary)
            Button("팝오버 열기") { AppDelegate.showBatteryStatus() }
                .disabled(!viewModel.preferences.showMenuBarIcon)
            Text("메뉴바 아이콘을 누르거나 위 버튼으로 팝오버를 열 수 있습니다. 상세 정보는 팝오버의 버튼으로 펼칠 수 있습니다.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }.padding(20).padding(.top, 12)
    }
}
