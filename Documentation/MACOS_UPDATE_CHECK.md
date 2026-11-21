# macOS 업데이트 후 점검

MacCharge의 80~100% 충전 제한은 비공개 PowerUI 프레임워크를 별도 프로세스(`MacChargePower`)에서 호출합니다. macOS 업데이트로 PowerUI가 바뀌거나 업데이트가 충전 제한을 바꿀 수 있습니다. 충전 제한 자체는 macOS 설정에 저장되므로 앱이 동작하지 않아도 유지되며, 시스템 설정 > 배터리에서 직접 바꿀 수 있습니다.

## 자동 점검 (빌드 21)

앱은 마지막으로 점검한 macOS 버전 문자열(`lastCheckedOSVersion`)을 저장합니다. 시작 시 버전이 바뀌었으면 첫 충전 설정 읽기가 끝난 뒤 한 번 판정합니다. 첫 설치 실행은 버전만 기록합니다.

| 결과 | 알림 | 할 일 |
|---|---|---|
| 설정 읽기 실패 (PowerUI 없음·변경·미지원) | "MacCharge 충전 제어를 사용할 수 없습니다" | 시스템 설정 > 배터리에서 제한을 직접 켜고, MacCharge 코드 수정 필요 |
| MacCharge가 적용한 값과 현재 값이 다름 | "macOS 업데이트 후 충전 제한이 바뀌었습니다" | MacCharge에서 다시 적용 (코드 수정 불필요) |
| 정상 | 없음 | 없음 |

알림은 버전마다 한 번만 보내고, 문제가 해결될 때까지 팝오버에 경고를 남깁니다. 외부 변경 원칙에 따라 하드웨어 설정을 자동으로 다시 쓰지 않습니다. 알림 권한이 꺼져 있으면 팝오버 경고만 표시됩니다(시스템 설정 > 알림 > MacCharge).

2026-11-21 실기기 확인: 저장 버전을 이전 값으로 바꿔 재실행하면 점검 후 현재 버전(27.2.1, 26B131)으로 갱신됨. 상한을 85%로 바꾼 상태에서 같은 시험을 하면 알림이 실제로 표시됨(usernoted `MacCharge.osUpdateCheck`). 시험 후 80% 복원.

## 수동 점검 순서

1. 기본 충전 제한 지원 상한 목록 확인 (현재 80/85/90/95/100):
   `dist/MacCharge.app/Contents/Helpers/MacChargePower status` → `supported`, `enabled`, `limit`
2. 오류 `Unknown PowerUI ABI; all control disabled`가 나오면 PowerUI 형식이 바뀐 것입니다. `Sources/MacChargePower/main.m`의 클래스·셀렉터·타입 인코딩 점검이 필요합니다.
3. SMC 충전 관련 키 변화 확인(읽기 전용): `CHLT`(기본 상한, 현재 `50 05 05` = 80%, 쓰기 불가), `CHIE`(어댑터 차단, 유일하게 쓰기 가능한 충전 키). 새 쓰기 가능 키가 생기면 50~79% 지원을 다시 검토할 수 있습니다.
4. 케이블 뽑기/꽂기 후 메뉴바 아이콘 반응을 `--trace-power`와 `pmset -g pslog`로 비교합니다([POWER_TRACE.md](POWER_TRACE.md)).
5. Apple의 보정 충전(상한을 무시하고 100% 충전)은 앱이 막지 못합니다. 알단테 개발자도 macOS 26.7부터 같은 제약을 밝혔습니다.
