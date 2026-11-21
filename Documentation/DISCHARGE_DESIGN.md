# 방전 기능 구현 중 — 2026-11-21

## 실제 확인

- 사용자 요청: 어댑터 연결 중 목표 상한까지 방전 기능 구현, 리소스 최적화 필수. 미검증 SMC 명령 실행 금지 원칙 유지.
- Mac16,5 / macOS 27.2.1 (26B131). 새 읽기 전용 MacChargeSMCProbe는 CHIE의 1바이트 hex_ 형식, 현재 값 0을 실제로 확인했습니다. 쓰기는 아직 한 번도 실행하지 않았습니다.
- 최초 ui8 가정은 실제 metadata가 hex_여서 거부했습니다. 공개 기술 문서와 소스에서 CHIE hex_임을 확인한 뒤 읽기만 허용했습니다.
- `pmset -g batt` 최근: 100%, Battery Power, discharging. 충전 상한은 enabled=true/limit=80입니다. 이는 케이블 분리 상태의 자연 방전이며 강제 방전으로 표시하면 안 됩니다.
- 참고 MIT 소스: `.build/research/battery-limit-macos27`, CHIE 00=어댑터 사용, 08=어댑터 차단. 확인된 저자 기종은 Mac16,12이며 이 Mac의 실제 쓰기 검증은 별도입니다. LICENSE.reference를 보존했습니다.
- SMCProbe에는 command 5/9 읽기만 있고 command 6 쓰기 코드가 없습니다. 구분: 키 조회 성공 != 쓰기 권한/실제 방전 확인.

## 다음 구현 / 제약

1. 별도 root Helper를 만들되 임의 SMC 키/바이트·경로·쉘 명령을 받지 않습니다. CHIE 00/08만 고정. 형식 hex_, 크기 1, 현재 값 00/08만 허용.
2. root-owned 고정 경로 설치 및 MachService. sudoers나 passwordless sudo 규칙은 만들지 않습니다.
3. 공개 NSXPCListener.setConnectionCodeSigningRequirement(macOS 13+)로 정확한 앱 CDHash/identifier를 검증하고, 설치 승인 사용자의 UID만 허용합니다. Helper 상태 파일과 설정은 root 소유/비쓰기 권한, 심볼릭 링크 거부. 앱은 privileged MachService와 번들 Helper 코드 서명을 검증합니다.
4. 첫 실행은 root 설치 승인과 실제 호환성 짧은 시험이 필요합니다. 설치/보안 접근 확대는 코드·스크립트·테스트·설치 변경 내역을 완성한 뒤 사용자에게 최종 승인 요청합니다. 관리자 암호를 대화에서 받지 않습니다.
5. 실제 방전은 기본 네이티브 80~95% 상한을 먼저 적용한 상태에서만 시작. 목표도 해당 상한이며 Top Up과 동시 실행 금지. CHIE로 50% 상한 지원을 임의로 주장하지 않습니다.
6. root가 독립적으로 실제 배터리 값을 읽어 목표 도달·조회 실패·클라이언트 연결 종료·15초 임대 갱신 만료·최대 4시간·잠자기 진입 때 어댑터를 복원합니다. 앱 종료/비정상 종료/Helper 재시작을 위한 원본 값 저널을 쓰기 전에 저장합니다. 실패 시 기록을 지우지 않습니다.
7. 기존 앱 5초 수집으로 임대를 갱신. root 5초 안전 감시는 활성 방전 중에만, idle에서는 XPC 대기. 추가 subprocess 폴링 루프/애니메이션 없음.
8. 처음에는 3초 정도의 원복 보장 호환성 시험으로 key readback 및 실제 Battery Power 전환을 확인한 뒤에만 방전 버튼 활성화. 외부 디스플레이/PD 재협상 진동 시 재쓰기 반복을 하지 않고 중단/복원.
9. 설치/실기기 시험이 끝나기 전에는 구현 완료·작동 확인으로 표시하지 않습니다. 앱에서는 읽기/권한 필요/제어 미검증/실제 활성 상태를 분리합니다.

## 최신 앱 / 기존 시험 상태

- build 14 앱·DMG는 `.build/visual-package.log` 빌드와 검증 통과. 최종 최신 자동 테스트는 총 56개 중 54개 통과, 하드웨어 2개 제외. 새 SMCProbe target만 이후 추가됨.
- 새 시각화/Top Up/온도 알림/유휴 잠자기 방지 구현됨. 실제 Top Up 80→100→취소80 및 원본 복원 확인. 완충/분리 전체 주기는 아직 미검증.
- AlDente 재시작 시 Helper 업데이트 창이 떠서 업데이트는 하지 않음. 활성 상태 보기로 본체 종료 확인. 시스템 상한80과 AlDente chargeVal80을 원복했고, 현재 AlDente는 종료 상태. 라이선스/업데이트 설정은 변경하지 않음.
- Main app은 마지막 빌드 교체 때 종료한 상태라, 새 UI 실행 확인/리소스 실측을 마친 뒤 남겨 두어야 함.

## 근거

- https://github.com/ldubs9/battery-limit-macos27 (MIT, 검토용 clone만 수행, install.sh 실행하지 않음)
- https://amperebattery.app/tech.html (CHIE hex_ 및 root 쓰기)
- https://github.com/actuallymentor/battery/issues/410 (CHIE 00/08 및 일부 펌웨어 20/28 사례: 미지원 값은 차단)
- 설치 SDK Foundation/NSXPCConnection.h: listener의 connection code-signing requirement 검증 API 확인.

## 최신 사용자 지시 및 UI 작업

사용자가 현재 실행 중인 AlDente를 종료하거나 업데이트하지 말라고 명시했습니다. 이전 제어 시험 허용보다 우선합니다. 향후 AlDente 실행 중 충전/SMC 쓰기 시험을 하지 않습니다. 읽기 확인 버전은 1.39.3, 실행 PID51538 당시 확인. 이후 UI는 읽기/탐색만 수행했고 자동 방전이 on임을 확인했습니다. `pmset Battery Power`만으로 물리 케이블 분리/AlDente 강제 방전을 구분할 수 없으므로, 앞선 자연 방전 추정은 확정 사실이 아닙니다.

사용자는 전체 보이는 UI를 AlDente와 같게 맞추도록 우선 요청했습니다. ReferenceDashboard/ReferenceCharging/ReferenceStyle/ReferenceSettingsPages, AppResources, SessionTelemetry를 추가하고 메인 PreferencesWindow를 원본 메뉴/폭/카드/폰트 스타일로 재구성 중입니다. 원본 설정 창700×700, 대시보드1100×700, sidebar200pt. 원본 AlDente는 대시보드로 탐색만 했고 현재 계속 실행 중입니다.

새 telemetry 읽기 검증: AppleSmartBattery InstantAmperage=-31mA, Voltage=12233mV, PowerTelemetryData.BatteryPower=-379mW, SystemLoad=40629mW, SystemPowerIn=40250mW, SystemCurrentIn=2015mA, SystemVoltageIn=19977mV. AdapterDetails Current4800mA/AdapterVoltage20000mV/Watts96. 직접 제공된 값만 읽고 없는 전력은 추정하지 않습니다.

리소스: 실제 MacCharge 유휴 단일 관측 CPU0.0%, RSS94656KiB(약92.4MiB). 새 SessionTelemetry는 별도 타이머 없이 기존5초 성공 샘플을 재사용, 최대360개 메모리 데이터(약30분), getrusage/Mach currentRSS 직접 조회. CLI subprocess나DB 없음. 메뉴바 AppKit 속성 재적용도 표시 상태가 달라질 때만 수행하도록 캐시했습니다.

ReferenceUI 배터리 일러스트 4개는 사용자 명시 요청으로 로컬 AlDente 리소스에서 읽기 복사했습니다. Scripts/import-reference-ui.swift, Sources/MacCharge/Resources/ReferenceUI. 별도 소유권 출처 문서 필요. 앱 이름/M 로고는 자체 유지.

현재 마지막 `Scripts/check.sh`는 Reference 초기 UI 포함 총56 테스트 통과(54+HW2skip). 이후 telemetry3개 테스트와 area-fill/error 표시 수정 추가 후 재검증 필요. Package에는 MacChargeSMCProbe도 추가되어 있으나 package-app.sh는 아직 probe 바이너리/라이선스를 번들 복사하지 않습니다.
