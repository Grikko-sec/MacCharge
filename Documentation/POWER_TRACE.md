# 전원 변경 지연 측정

현재 상태 판단은 기존 IOPS 우선순위를 유지합니다. `ExternalConnected`는 IOPS 전원 상태를 읽지 못할 때만 사용합니다. 강제 방전과 물리적 케이블 분리를 동일한 것으로 추론하지 않습니다. Helper의 방전 세션은 기존 앱 내부 상태로 관리합니다.

## 로그 수집

첫 터미널에서 앱 전용 로그를 수집합니다.

```sh
/usr/bin/log stream --style compact --level info --predicate 'subsystem == "com.maccharge" AND category == "PowerTrace"' > /tmp/maccharge-power-trace.log
```

기존 MacCharge를 정상 종료한 뒤 두 번째 터미널에서 실행합니다. 새 앱 서명에 맞는 Helper 업데이트는 기존 설치 흐름을 따릅니다.

```sh
dist/MacCharge.app/Contents/MacOS/MacCharge --trace-power
```

환경 변수 `MACCHARGE_TRACE_POWER=1`도 같은 옵션입니다. 옵션 없이 실행하면 추가 드라이버 알림, 원본 값 기록, 화면 그리기 계측이 꺼집니다. 진단 로그 기능 자체는 충전·방전 명령을 보내지 않습니다. 앱의 기존 자동 제어 설정은 그대로 적용됩니다.

`log stream`을 실행할 수 없는 환경에서는 별도 수집 터미널 대신 다음처럼 프로세스의 진단 출력을 저장할 수 있습니다. 이 방식은 읽기 전용 `--diagnose` 실행으로 원본 값·상태 판단 로그 출력을 확인했습니다.

```sh
OS_ACTIVITY_DT_MODE=YES dist/MacCharge.app/Contents/MacOS/MacCharge --trace-power > /tmp/maccharge-power-trace.log 2>&1
```

다른 터미널에서 OS 전원 변경도 비교할 수 있습니다.

```sh
pmset -g pslog
```

`pmset` 출력의 벽시계 시간과 앱의 `mono_ms`를 직접 빼면 안 됩니다. 앱 로그의 외부 타임스탬프로 두 로그의 대략적인 순서를 맞추고, 앱 내부 지연은 `mono_ms`끼리 비교합니다. `mono_ms`는 모든 앱 계측 지점에서 `mach_continuous_time`을 밀리초로 변환한 값입니다. 로그 출력 순서보다 이 값을 기준으로 정렬하며, PID별로 나누어 봅니다.

## 계측 지점

| stage | 의미 |
| --- | --- |
| `registration.iops`, `registration.interest` | 알림 등록 결과. 두 소스 모두 common modes 사용 |
| `callback.iops` | IOPS 콜백 진입 |
| `callback.interest` | 드라이버 interest 콜백 진입, 원본 messageType 16진수 포함 |
| `callback.timer` | 5초 보조 타이머 진입 |
| `refresh.request` | 메인 액터 갱신 요청, 실행·잠자기·읽기 진행 여부 |
| `read.begin` | reader 액터가 실제 읽기를 시작 |
| `raw.iops` | IOPS 원본 전원·충전·완충·용량 필드 |
| `raw.registry` | ExternalConnected, AppleRawExternalConnected, ExternalChargeCapable, IsCharging, FullyCharged, InstantAmperage 원본 |
| `raw.adapter` | AdapterDetails의 Watts, Current, AdapterVoltage. 없으면 unavailable |
| `read.decoded` | 상태 판단 완료, sample ID 포함 |
| `snapshot.publish` | 메인 액터의 이전·다음 snapshot, sample ID 포함 |
| `ui.status.enqueue`, `ui.status.receive` | 메뉴바 변경 전달 예약·메인 런루프 수신 |
| `ui.status.applied` | 메뉴바 속성 적용 완료, sample ID 및 내부 방전 phase 포함 |
| `ui.swiftui.update` | 표시 중인 대시보드·팝오버의 AppKit 계측 뷰 업데이트 |
| `ui.appkit.draw` | 해당 계측 뷰의 AppKit draw 호출 |

`sample`은 snapshot의 생성 시각으로 만든 식별자이며 지연 계산용 시계가 아닙니다. 원본 두 데이터 소스는 순차적으로 읽으므로 완전히 같은 시각의 원자적 샘플이 아닙니다. AdapterDetails는 비교에 필요한 전기적 필드만 기록합니다. 누락과 false를 구분합니다.

화면 계측은 실제 디스플레이 스캔아웃 시점까지 측정하지 않습니다. 특히 `ui.status.applied`는 메뉴바 속성 설정 완료이며 아이콘의 픽셀 표시 완료가 아닙니다. `ui.appkit.draw` 역시 계측 뷰의 그리기 호출입니다. 메뉴바만 표시 중이면 대시보드 draw 로그가 없는 것은 정상입니다. 상태가 바뀌지 않은 샘플에는 메뉴바 적용 로그가 생략될 수 있습니다.

진단 실행에서만 interest 알림이 기존 갱신 경로도 호출합니다. 따라서 진단 실행은 일반 실행과 알림 수가 다를 수 있습니다. 실제 messageType과 두 알림의 선후관계는 케이블 시험 전까지 미확인입니다.

## 실기기 비교 표

측정자가 케이블 조작 시점을 따로 표시하고 각 행의 로그 구간을 보관합니다. 아직 실제 조합 시험은 수행하지 않았습니다.

| 강제 방전 | 케이블 | ExternalConnected / ExternalChargeCapable / IsCharging | AdapterDetails | IOPS Power Source State | 내부 방전 phase |
| --- | --- | --- | --- | --- | --- |
| OFF | 연결 | 미측정 | 미측정 | 미측정 | 미측정 |
| OFF | 분리 | 미측정 | 미측정 | 미측정 | 미측정 |
| ON | 연결 | 미측정 | 미측정 | 미측정 | 미측정 |
| ON에서 분리 | 분리 | 미측정 | 미측정 | 미측정 | 미측정 |

ON에서 분리하면 기존 제어가 종료·복원될 수 있으므로 분리 전후 phase를 함께 기록합니다. 메뉴를 닫은 상태와 연 상태도 비교합니다. 콜백 이전 지연과 물리적 분리 시각은 앱 로그만으로 확정할 수 없습니다. 콜백→read.begin, read.begin→read.decoded, read.decoded→snapshot.publish, snapshot.publish→UI 단계를 나누어 확인한 뒤 알림 경로나 필드 우선순위를 결정합니다.
