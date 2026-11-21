# MacCharge 1.0 구현 및 검증 계획

2026-11-20 (Asia/Seoul) 기준. 개발 환경에서 확인한 OS는 요청한 27.2의 패치 버전인 **macOS 27.2.1 (26B131)**, Xcode 27.2 (27B52), Swift 6.4.2, arm64, 모델 Mac16,5입니다.

## 확정 범위

- SwiftUI 메뉴바 팝오버, AppKit 설정 창, Dock/메뉴바 표시 각각 전환. 마지막 접근 경로는 유지.
- AlDente 1.39.3에서 관찰한 상단 제한값/작업 버튼, 파란 배터리 바, 상태/전원/상세 카드 배치 재현. 자체 M 앱 아이콘 및 사용자 요청의 메뉴바 참조 리소스, 불투명 배경, 라이트/다크 대응.
- 5초 IOPowerSources 갱신과 변경 알림, 잠자기 중 타이머 중단, 깨우기 후 즉시 읽기. 오류 시 이전 값 표시.
- IOKit registry 선택 정보: mAh, 설계/최대 용량, 사이클, 조회 가능한 온도. 누락값 N/A.
- 네이티브 충전 제한 후보: PowerUI 비공개 인터페이스. 80/85/90/95/100만 허용. **50~79는 지원 확인 전 비활성화.**
- 충전 제어 설정과 실제 배터리 상태를 분리. 읽기 성공만으로 실제 충전 중지 검증 완료라 주장하지 않음.
- 설정 원본을 먼저 저장하고 요청 실패 시 복원. 외부 설정 변경/다른 충전 앱 감지 시 쓰기 중단.
- SMAppService 로그인 자동 실행 UI. 사용자가 켤 때만 등록.
- MacCharge.app 및 드래그 설치용 DMG. 로컬 ad-hoc 서명. Developer ID/공증 전.

사용자 범위 변경으로 Sailing, Top Up, Calibration, Heat Protection은 지원 여부 조사 후 포함합니다. Top Up은 시험 기능으로 구현하고, 나머지 미검증 중단·방전 제어는 비활성화합니다. 온도 알림·목표까지 유휴 잠자기 방지·시각화를 확장합니다. 기록/그래프, DB, 클라우드, 자동 업데이트는 제외합니다. 기존 requestedChargeState 참조와 선택 UI를 제거했고 설정 저장 시 레거시 키를 정리합니다.

## 충전 제어 조사 결과

- 공개 SDK IOKit 헤더에서는 내장 배터리의 상한을 쓰는 공개 API를 찾지 못했습니다. 단순한 IOPowerSources 데이터 조회와 충전 제어는 별개입니다.
- Apple은 Apple Silicon에서 네이티브 80~100% 충전 제한을 제공하며 상태 추정 보정을 위해 때때로 100% 충전을 할 수 있다고 설명합니다. 따라서 상한 등록을 절대적 하드웨어 차단과 동일시하지 않습니다.
- 구형 AlDente 공개 소스의 SMC 구현은 최신 AlDente 1.39.3의 제어 엔진 소스가 아닙니다. macOS 27에서 구형 키 사용을 추정하지 않았고 **SMC 명령은 실행하지 않았습니다.**
- 샌드박스 내부에서 PowerUI 지원은 false, 실제 사용자 세션의 읽기 전용 프로브에서는 true였습니다. sandbox 제한과 하드웨어 미지원은 혼동하지 않아야 합니다.
- PowerUI ObjC 클래스/메서드 ABI를 런타임에서 조회했습니다. JXA의 NSError 포인터 브리징 탐색은 자식 프로세스에서 충돌했으므로 앱에서는 JXA 경로를 사용하지 않습니다. Objective-C 도구가 예상 ABI를 확인한 뒤 고정된 메서드만 호출합니다.
- **AlDente 1.39.3과 Helper가 설치되어 있고 AlDente가 실행 중입니다.** 충전 제어 시험 전에는 AlDente의 정책 복원/제어 해제 및 종료가 필요합니다. 앱 삭제는 현재 하지 않습니다.
- `MacChargePower status`는 사용자 세션에서 supported=true, enabled=true, limit=80을 반환했습니다. 이는 설정 조회이며 MacCharge가 적용했다는 뜻이 아닙니다.
- 비공개 API는 업데이트로 바뀔 수 있습니다. ABI가 다르거나 지원이 확인되지 않으면 동작을 차단합니다. 관리자 Helper로 Apple 전용 entitlement 제한을 우회할 수 있다고 가정하지 않습니다.

## 제어 및 복원 구조

`BatterySnapshot`/`BatteryMonitor` → `BatteryViewModel` → SwiftUI UI.
`PreferencesService` → 요청 상한, 표시 설정, 원본/기대 설정 복원 기록.
`ChargeController` → 충돌 검사, 원본 저장, 적용, 다시 읽기 검증, 실패 시 롤백.
`NativePowerBackend` → 서명된 앱 내부의 비권한 Objective-C `MacChargePower` 자식 프로세스.

시작·깨우기·전원 변경·60초 간격 확인 시에는 읽기만 수행합니다. 정상적으로 등록된 네이티브 설정은 시스템이 유지합니다. 변경되었다면 재강제하지 않고 사용자에게 오류를 표시합니다. 충전 제한 해제/제거 준비는 앱이 캡처한 원래 설정으로 복원합니다. 복원 기록은 성공 확인 전 삭제하지 않습니다. 일반 종료는 정책을 유지합니다. 강제 종료/직접 삭제 시 네이티브 정책이 남을 수 있어 앱 재실행 또는 시스템 배터리 설정에서 복원할 수 있습니다.

## 3~4일 검증 순서 (예상)

1. 1일차: 호환성 읽기 조사, 데이터 수집, UI/설정, 제어 엔진의 모의 시험, 앱/DMG 생성.
2. 2일차: AlDente 정리 후 네이티브 적용/해제, 상한 도달 전후 실제 전류/상태 관찰, 원본 복원 검증. 80·85·90·95·100 각 값. 단순 설정 read-back과 실제 중지 결과를 따로 기록.
3. 3일차: AC 연결/분리, 잠자기/깨우기, 재부팅/로그인, 표시 on/off, 제거 복원 검증. 전원 연결, 저부하/고부하 조건에서 CPU/메모리 관찰.
4. 4일차: 실패/복원/접근성 수정, 최종 UI 확인, 배포용 서명·공증 자격 확보 시 배포 패키지 검증.

실제 하드웨어 시험 전까지 실사용 완료로 표시하지 않습니다. 처음에는 읽기 전용 검증을 수행했고 이후 사용자가 AlDente 해제·종료 및 실제 제어 시험을 승인했습니다. 실제 결과는 VALIDATION.md에 기록합니다.

## 참고한 1차 자료

- Apple: [IOPowerSources 데이터 접근](https://developer.apple.com/documentation/iokit/1523839-iopscopypowersourcesinfo), [전원 변경 알림](https://developer.apple.com/documentation/iokit/1523868-iopsnotificationcreaterunloopsou)
- Apple: [충전 최적화 및 충전 상한](https://support.apple.com/en-us/102338), [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)
- AlDente 개발자: [1.39.3/1.39 변경점](https://github.com/AppHouseKitchen/AlDente-Battery_Care_and_Monitoring/discussions/1827), [기존 공개 Helper](https://github.com/AppHouseKitchen/AlDente-Battery_Care_and_Monitoring/blob/master/AlDente/Helper.swift)
- Battery 기여자: [macOS 27 네이티브 제어 PR #480](https://github.com/actuallymentor/battery/pull/480) — 병합 완료/모든 모델 지원의 증거가 아님.
- [battery-limit-macos27](https://github.com/ldubs9/battery-limit-macos27) — 별도 모델의 개인용 구현, 호환성 탐색 참고에 한정.

확장 기능별 실제 지원·시험 범위는 [FEATURE_SUPPORT.md](FEATURE_SUPPORT.md)를 기준으로 합니다.
