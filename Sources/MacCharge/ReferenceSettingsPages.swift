import SwiftUI

extension PreferencesWindow {
    var referenceSleep: some View {
        SettingsPage(section: .sleep) {
            SettingsGroup(title: "충전 중 잠자기", footer: "전원이 연결되고 실제 충전 중일 때만 동작합니다. 덮개 닫기와 직접 선택한 잠자기는 막지 않습니다.") {
                SettingsRow(icon: "moon.zzz", title: "충전 제한 도달까지 유휴 잠자기 방지",
                            detail: viewModel.sleepPrevention.isActive ? "목표 잔량까지 충전 중 · 유휴 잠자기 방지" : "대기 중", tint: .indigo) {
                    Toggle("유휴 잠자기 방지", isOn: Binding(get: { viewModel.preferences.keepAwakeUntilLimit },
                        set: { viewModel.preferences.setKeepAwakeUntilLimit($0) })).labelsHidden()
                }
                if let error = viewModel.sleepPrevention.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.orange).padding(.leading, 40).padding(.bottom, 6)
                }
            }
            SettingsGroup(title: "지금 잠자기를 막는 항목", footer: "화면만 잠그면 위 항목이 유휴 잠자기를 막아 배터리가 계속 줄 수 있습니다. 덮개를 닫으면 대부분 잠자기에 들어갑니다. pmset -g assertions와 같은 정보입니다.") {
                SleepBlockersRows()
            }
            SettingsGroup(title: "기록") {
                SettingsRow(icon: "sunrise", title: "마지막 잠자기 복귀", tint: .indigo,
                            value: viewModel.monitor.lastWake?.formatted(date: .omitted, time: .standard) ?? "N/A")
            }
        }.toggleStyle(ChargeSwitchStyle()).tint(.blue)
    }
    var referenceEnergy: some View {
        let sample = viewModel.monitor.snapshot
        func watts(_ value: Double?) -> String { value.map { String(format: "%.1f W", $0) } ?? "N/A" }
        return SettingsPage(section: .energy) {
            SettingsGroup(title: "시스템", footer: "현재 시스템 설정과 배터리 측정값을 읽어 표시합니다.") {
                SettingsRow(icon: "leaf", title: "저전력 모드", tint: .teal, value: viewModel.lowPowerModeText)
                RowDivider()
                SettingsRow(icon: "thermometer.medium", title: "시스템 열부하", tint: .orange, value: viewModel.thermalPressureText)
                RowDivider()
                SettingsRow(icon: "powerplug", title: "전원 어댑터", detail: sample?.adapterRatedWatts.map { "정격 \($0) W" }, tint: .green,
                            value: sample?.adapterConnected.map { $0 ? "연결됨" : "분리됨" } ?? "N/A")
                RowDivider()
                SettingsRow(icon: "bolt.fill", title: "시스템 부하", detail: "Mac 전체 소비 전력", tint: .purple, value: watts(sample?.systemLoadWatts))
                RowDivider()
                SettingsRow(icon: "battery.75percent", title: "배터리 전력", detail: "양수 충전 · 음수 방전", tint: .green, value: watts(sample?.batteryPowerWatts))
            }
            SettingsGroup(title: "MacCharge 리소스", footer: "MacCharge 자체가 쓰는 CPU와 메모리입니다. 배터리 읽기는 5초 간격입니다.") {
                SettingsRow(icon: "cpu", title: "CPU", detail: "최근 수집 구간", tint: .blue,
                            value: viewModel.telemetry.resources.cpuPercentage.map { String(format: "%.1f%%", $0) } ?? "N/A")
                RowDivider()
                SettingsRow(icon: "memorychip", title: "메모리", tint: .blue,
                            value: viewModel.telemetry.resources.residentBytes.map { String(format: "%.1f MiB", Double($0) / 1_048_576) } ?? "N/A")
            }
        }
    }
    var referenceShortcuts: some View {
        SettingsPage(section: .shortcuts) {
            SettingsGroup(title: "키보드 단축키", footer: "MacCharge가 활성화되어 있을 때 사용할 수 있습니다. 배터리 상태 보기는 메뉴바 아이콘이 표시되어 있어야 합니다.") {
                SettingsRow(icon: "battery.100percent", title: "배터리 상태 보기", tint: .purple) { KeyCaps(keys: ["⌘", "B"]) }
                RowDivider()
                SettingsRow(icon: "gearshape", title: "설정 열기", tint: .purple) { KeyCaps(keys: ["⌘", ","]) }
                RowDivider()
                SettingsRow(icon: "power", title: "MacCharge 종료", tint: .purple) { KeyCaps(keys: ["⌘", "Q"]) }
            }
            SettingsGroup(title: "팝오버 키", footer: "팝오버가 열려 있을 때 동작합니다. 바꾼 상한은 잠시 뒤 자동 적용됩니다.") {
                SettingsRow(icon: "arrow.left.arrow.right", title: "상한 5% 낮추기 · 높이기", tint: .purple) { KeyCaps(keys: ["←", "→"]) }
                RowDivider()
                SettingsRow(icon: "return", title: "바로 적용", tint: .purple) { KeyCaps(keys: ["Return"]) }
            }
            SettingsGroup(title: "단축어 앱", footer: "단축어 앱에서 ‘MacCharge’를 검색해 동작을 추가합니다. MacCharge가 등록하지 않은 상한은 바꾸지 않습니다.") {
                SettingsRow(icon: "square.stack.3d.up", title: "충전 상한 설정", detail: "80~100% 중 선택해 적용하고 다시 읽어 확인", tint: .purple) {
                    Button("단축어 열기") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app"))
                    }.controlSize(.small)
                }
            }
            SettingsGroup(title: "빠른 열기") {
                SettingsRow(icon: "rectangle.on.rectangle", title: "배터리 상태 보기", detail: "메뉴바 팝오버를 엽니다.", tint: .purple) {
                    Button("열기") { AppDelegate.showBatteryStatus() }.controlSize(.small)
                        .disabled(!viewModel.preferences.showMenuBarIcon)
                }
            }
        }
    }
    var referencePopover: some View {
        SettingsPage(section: .popover) {
            SettingsGroup(title: "선택 항목", footer: "선택한 항목은 즉시 반영되며 자동 저장됩니다.") {
                SettingsRow(icon: "arrow.right.circle", title: "전원 흐름", detail: "어댑터 → Mac → 배터리 전력 흐름", tint: .blue) {
                    Toggle("전원 흐름 표시", isOn: Binding(get: { viewModel.preferences.showPopoverPowerFlow }, set: {
                        viewModel.preferences.setPopoverDisplay(powerFlow: $0, batteryStats: viewModel.preferences.showPopoverBatteryStats)
                    })).labelsHidden()
                }
                RowDivider()
                SettingsRow(icon: "list.bullet.rectangle", title: "배터리 사양", detail: "사이클 · 온도 · 설계 대비 최대 용량 · 상세 정보", tint: .blue) {
                    Toggle("배터리 사양 표시", isOn: Binding(get: { viewModel.preferences.showPopoverBatteryStats }, set: {
                        viewModel.preferences.setPopoverDisplay(powerFlow: viewModel.preferences.showPopoverPowerFlow, batteryStats: $0)
                    })).labelsHidden()
                }
            }
            SettingsGroup(title: "항상 표시") {
                SettingsRow(icon: "slider.horizontal.3", title: "상한 조절 · 잔량 막대", detail: "−/+ · 슬라이더 · 다음 동작 안내", tint: .secondary, value: "항상")
                RowDivider()
                SettingsRow(icon: "info.circle", title: "충전 상태 · 오류 안내", tint: .secondary, value: "항상")
                RowDivider()
                SettingsRow(icon: "arrow.down.circle", title: "업데이트 버튼", tint: .secondary, value: "항상")
            }
            SettingsGroup(title: "열기") {
                SettingsRow(icon: "menubar.arrow.up.rectangle", title: "팝오버 열기", detail: "메뉴바 아이콘을 눌러도 열립니다.", tint: .blue) {
                    Button("열기") { AppDelegate.showBatteryStatus() }.controlSize(.small)
                        .disabled(!viewModel.preferences.showMenuBarIcon)
                }
            }
        }.toggleStyle(ChargeSwitchStyle()).tint(.blue)
    }
}

struct KeyCaps: View {
    let keys: [String]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { key in
                Text(key).font(.system(size: 12, weight: .medium, design: .rounded))
                    .padding(.horizontal, 7).padding(.vertical, 3).frame(minWidth: 24)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)) }
            }
        }
    }
}
