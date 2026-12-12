# MacCharge

Apple Silicon macOS용 배터리 충전 관리 앱. Swift 6.4.2 / Xcode 27.2 / Swift Package Manager.

```sh
swift build
swift test
Scripts/package-app.sh
Scripts/package-dmg.sh
```

## 업데이트와 배포

설치된 앱은 실행할 때와 6시간마다 [GitHub 최신 Release](https://github.com/Grikko-sec/MacCharge/releases/latest)를 확인합니다. 더 높은 빌드가 있으면 알림을 한 번 보내고 팝오버 아래에 ‘빌드 N 업데이트’ 버튼을 표시합니다. 누르면 `MacCharge.zip`을 내려받아 `MacCharge.zip.sha256` 체크섬, 앱 ID·빌드 번호, 코드 서명 무결성을 확인한 뒤 앱을 종료하고 교체·재실행합니다(교체 실패 시 이전 앱 복원). 팝오버의 ‘업데이트 확인’, 설정 > 기타의 업데이트 카드, 앱 메뉴 ‘업데이트 확인…’으로 직접 확인할 수 있습니다.

새 버전 배포: `Packaging/Info.plist`의 `CFBundleVersion`을 올리고 커밋한 뒤 `Scripts/release.sh "변경 내용"`을 실행합니다. 빌드·ZIP·체크섬·DMG를 만들고 `v<버전>-build<N>` Release로 올립니다.

출력: `dist/MacCharge.app`, `dist/MacCharge-1.0.dmg`. 기본은 메뉴바 상주/Dock 숨김. Dock 표시는 일반 설정에서, 메뉴바 아이콘과 백분율은 메뉴바 설정에서 전환합니다. 첫 실행과 앱을 다시 열 때는 설정 창을 표시합니다. 이후 로그인 실행은 메뉴바에 상주합니다.

대시보드에 잔량 게이지·상한/용량 비교·전원 흐름 시각화를 표시합니다. 확장 기능에서 Top Up(시험), 온도 알림, 목표 잔량까지 유휴 잠자기 방지를 사용할 수 있습니다. 지원/검증 범위는 [FEATURE_SUPPORT](Documentation/FEATURE_SUPPORT.md)에 기록합니다. Sailing 등 미검증 제어는 활성화하지 않습니다. 교정(Calibration)과 충전 차단형 과열 방지는 이 Mac에서 Helper 없이 구현할 수 없어 화면에서 제거했고, 과열은 온도 알림(macOS 알림)으로 알립니다.

현재는 **실기기 85% 충전 재개 → 80% 충전 중지 및 원본 복원을 확인한 개발 빌드**입니다. 재부팅·로그인 시험은 남아 있습니다. AlDente 실행 중이면 제어를 차단합니다. 전원 변경·깨우기·60초 간격으로 설정을 읽어 외부 변경을 감지하며 자동으로 덮어쓰지 않습니다. 네이티브 제어는 80~100%를 5% 간격으로 제공하며 50~79%는 미지원입니다. 비공개 PowerUI를 별도 비권한 프로세스로 호출하고 SMC 쓰기는 사용하지 않습니다. 설정 등록과 실제 충전 중지 검증을 구분합니다.

기본 배터리 정보는 IOPowerSources, 상세 정보는 읽기 전용 IORegistry에서 가져옵니다. 제공되지 않는 정보는 N/A입니다. 로그인 자동 실행은 설정에서 직접 켤 수 있습니다. 제어를 사용한 뒤 앱 제거 시 **충전 > 설정 복원 및 제거 준비**를 먼저 실행하세요.

읽기 전용 진단과 UI 렌더링:

```sh
dist/MacCharge.app/Contents/MacOS/MacCharge --diagnose
dist/MacCharge.app/Contents/MacOS/MacCharge --render-ui dist/ui-review
```

자세한 구현 범위·호환성·진행 계획은 [PLAN](Documentation/PLAN.md), 확인된 결과와 남은 하드웨어 시험은 [검증 기록](Documentation/VALIDATION.md)을 참조하세요.

패키지는 로컬 ad-hoc 서명이며 Developer ID 서명/Apple 공증 전입니다.

## 빌드 15 개발 상태

AlDente 참조 구조의 대시보드/설정 UI, 메모리 내 30분 세션 그래프, 전류·전압·전력 및 앱 CPU/RSS, 팝오버 표시 설정을 추가했습니다. 선택적 방전 Helper는 구현했으나 **설치/실제 쓰기/방전 미검증**입니다. 기본 빌드/테스트/패키지는 Helper를 설치하거나 SMC를 쓰지 않습니다. 검토 가능한 설치 내역 및 남은 시험은 [DISCHARGE_HELPER.md](Documentation/DISCHARGE_HELPER.md), 최종 검증 기록은 [VALIDATION.md](Documentation/VALIDATION.md)를 참조하세요. 기존 ‘SMC 미사용’ 설명은 기본 모니터링/네이티브 제어 경로에 해당합니다.


## 후속 기능

대시보드에 5/15/30분 세션 범위, 잔량 범위·평균 온도·평균 시스템 부하, 선택 범위 CSV와 현재 진단 보고서 저장, 메모리 세션 초기화를 추가했습니다. 자동 디스크 기록은 없고 사용자가 내보내기를 선택할 때만 저장합니다. 읽기 오류·잠자기 구간은 별도 세그먼트로 처리합니다.

일반 설정의 `충전 설정 복원 및 제거 준비`, 충전 화면의 방전 조건 안내·Helper 설치/복원 안내, 팝오버 직접 열기도 소스에 포함합니다. Top Up 취소·중단 후 후속 쓰기와 오래되거나 잘못된 샘플로 잠자기 방지를 유지하는 경로를 보강했습니다. 자동 검증은 Swift 113개와 설치기 18개가 통과했고 실제 충전 시험 2개는 제외했습니다. 실제 UI·root 설치·충전/방전 검증은 별도입니다.


빌드 25: 방전 엔진·권한 Helper·설치 스크립트를 소스에서 제거했습니다. 충전 제어는 macOS 기본 충전 제한만 사용하며 관리자 권한 구성요소가 없습니다. 읽기 전용 SMC 진단 도구(`MacChargeSMCProbe`)는 업데이트 점검용으로 남깁니다. 관리 중 상태 문구는 "충전 제한 적용 중 · 80%"로 표시합니다.

빌드 24: 동작하지 않는 잠긴 기능(항해, 50~79%, 방전, 잠자기·종료 시 충전 중단, 일정, 에너지 영향 앱 목록)을 화면에서 제거했습니다. 설정에는 실제로 동작하는 기능만 남습니다. DMG는 `Scripts/package-dmg.sh`로 `dist/MacCharge-1.0.dmg`에 만듭니다.

빌드 21: macOS 업데이트를 감지하면 충전 제어가 동작하는지, 적용한 제한이 유지되는지 한 번 점검하고 문제가 있으면 macOS 알림과 팝오버 경고로 알립니다(자동으로 다시 쓰지 않음). 점검 내용과 업데이트 후 수동 점검 순서는 [MACOS_UPDATE_CHECK](Documentation/MACOS_UPDATE_CHECK.md)를 참조하세요.

최신 패키지: **1.0.0 / 빌드 20**, `dist/MacCharge.app`, `dist/MacCharge-1.0-build20.zip` 및 ZIP SHA-256. 빌드 20은 전원 변경 반응 속도를 실기기 측정으로 개선했습니다. 케이블 분리는 OS 인식보다 약 1초 먼저, 연결은 OS 인식과 동시에 메뉴바 아이콘에 반영됩니다. 어댑터가 연결돼 있어도 배터리 전력을 쓰는 상태는 팝오버에도 ‘배터리 사용 중’으로 표시합니다. Swift 129개 통과(실기기 2개 제외), 재부팅 후 로그인 자동 실행과 80% 상한 유지를 확인했습니다. 빌드 19의 대시보드(잔량/상한 요약·세 지표 카드·잔량/온도/전력 그래프)와 스위치(켬=파랑/끔=회색)는 그대로입니다. 자세한 원인·측정·디버깅 과정은 [개발 히스토리](Documentation/DEVELOPMENT_HISTORY_2026-11-21.txt) [21]~[22]를 참조하세요.

중복 앱의 원인이던 DMG 준비용 복사본을 정리했습니다. 빌드 단계는 숨겨진 임시 폴더를 자동 정리하고, 실행은 사용자별 잠금으로 한 인스턴스만 유지합니다. 직접 앱을 열면 설정 창을 보여 주며 로그인 자동 실행은 조용히 유지합니다. 메뉴바 아이콘은 macOS의 자동 명암색을 사용합니다. DMG 제작이 불가능한 현재 환경에서는 ZIP을 사용하세요. 이전 빌드 15 DMG는 `dist/archive/build15`에 보관했습니다.
