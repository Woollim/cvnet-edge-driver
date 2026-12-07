# CVnet EW-11 SmartThings Edge 드라이버

SmartThings 허브가 LAN에서 EW-11 TCP 서버에 직접 연결합니다. SmartThings 앱에서 **주변 기기 검색**을 실행하면 브릿지 한 개를 만들고, 브릿지는 연결 후 조명, 보일러, 전열교환기, 가스밸브, 엘리베이터의 유효한 상태 프레임을 처음 받은 시점에 해당 자식 기기를 생성합니다.

```text
smarthome/
├── config.yml
├── fingerprints.yml
├── profiles/
│   ├── bridge.yaml
│   ├── light.yaml
│   ├── thermostat.yaml
│   ├── gas.yaml
│   ├── ventilation.yaml
│   └── elevator.yaml
├── src/
│   ├── init.lua
│   ├── cvnet_config.lua
│   ├── cvnet_protocol.lua
│   ├── devices.lua
│   └── transport.lua
└── tests/
    └── smoke.lua
```

## EW-11 및 프로토콜 설정

1. EW-11을 TCP 서버 및 투명 시리얼 전송 모드로 설정합니다. 공개 CVnet 설정의 UART 값은 9600 / 8N1입니다. 배선과 시리얼 설정은 대상 설치 환경에서 확인합니다. 허브에서 EW-11의 LAN IPv4 주소와 포트로 접속할 수 있어야 합니다. 드라이버 기본 포트는 8899입니다.
2. 기본값에서 드라이버는 수신만 합니다. 공개 CSH-5100 예시의 구조는 `F7 | 20 | 목적지 | 송신지 | 명령 | 데이터 8바이트 | ADD | AA`입니다. ADD는 헤더·푸터를 제외한 본문의 합을 256으로 나눈 나머지입니다. 실제 CSH-2120에서는 수신 로그와 대조하세요.
3. 자동 검색의 지원 주소와 슬롯 규칙, 기기 별칭과 조명 명령 값을 조정하려면 `src/cvnet_config.lua`를 수정합니다. 여러 조명 회로 또는 보일러가 한 상태 프레임을 공유할 수 있습니다.
4. 월패드에서 조명 상태를 확인하고 실측 명령 매핑을 `overrides`에 추가한 뒤 드라이버를 다시 설치합니다. 브릿지 설정에서 **Enable CVnet light commands**를 켜고 조명을 시험합니다. 현재 연결에서 해당 회로의 상태 프레임을 한 번 받아야 명령을 전송합니다. 보일러는 온도와 모드 표시를 지원합니다.

드라이버는 수신 버스가 유휴 상태일 때 한 번에 요청 하나를 전송합니다. 상태를 설정하는 명령은 응답 주소와 목표 상태를 확인합니다. 응답이 없으면 초기 전송 이후 최대 3번 재시도합니다. 연결이 끊기면 미완료 요청과 캐시를 폐기하고 다시 연결합니다.

## 추가 장치

| 장치 | 동작 |
| --- | --- |
| 전열교환기 | 켜기·끄기와 3단 풍량을 지원합니다. 앱의 밝기 수준 0%는 꺼짐이며, 33%·67%·100%가 각 풍량에 대응합니다. |
| 가스밸브 | 열림·닫힘 상태를 표시하고 닫기 명령을 지원합니다. |
| 엘리베이터 | 층 정보가 수신되면 호출 버튼을 등록합니다. 층은 로그에 표시합니다. 호출은 한 번 전송하며, 호출 성공 여부는 확인할 수 없습니다. |

전열교환기, 가스밸브, 엘리베이터 명령은 기본값에서 꺼져 있습니다. 실제 설치에서 각 장치의 상태와 패킷 매핑을 확인한 뒤 브릿지의 **Enable CVnet accessory commands**를 켜세요. 해당 장치의 상태가 현재 연결에서 관측돼야 전송합니다.

## 자식 기기 자동 등록

체크섬과 구조가 유효한 상태 프레임을 받으면 송신 주소와 데이터 슬롯으로 자식 기기를 등록합니다. 현재 기본 주소는 조명 `0x21`, `0x22`와 보일러 `0x4A`, `0x4B`입니다. 조명은 한 바이트씩, 보일러는 설정 온도·실내 온도 두 바이트씩 읽습니다. 예를 들어 `0x21`의 첫 번째 조명 슬롯은 키 `light-21-1`, 앱 이름 **조명 1**로 등록됩니다. `label_overrides`의 번호는 주소 순서와 각 주소의 데이터 슬롯으로 정해집니다. 조명 `0x21`은 1~8, `0x22`의 처음 두 슬롯은 9~10입니다. 보일러 `0x4A`는 1~4, `0x4B`는 5~8입니다. 보일러 9~10은 추가 주소의 패킷 규칙이 확인될 때 사용할 이름입니다. 슬롯에 해당하는 상태가 관측되지 않으면 번호는 건너뜁니다.

새 조명 슬롯의 꺼짐 값은 미사용 슬롯과 구분하기 어려워서, 처음 켜짐이 관측될 때 등록합니다. 이후에는 꺼짐도 반영합니다. 조명과 보일러의 개별 매핑은 기본 제공하지 않습니다. 조명 명령을 추가할 때는 실측한 값을 `overrides`에 넣고 자동 등록된 키를 사용하면 같은 자식 기기를 계속 사용할 수 있습니다. 등록 중 받은 최신 상태는 기기 초기화 때 반영됩니다.

프로토콜 참고 자료는 [CSH-5100 Home Assistant 애드온 매핑](https://github.com/bench87/cvnet-homeassistant-addon/blob/main/wallpad/config/configurations.yml)과 [ESPHome CVnet 설정](https://github.com/eigger/espcomponents/blob/master/packages/wallpad/cvnet/cvnet.yaml)입니다.

## 패키징 및 설치

Node.js가 설치된 맥에서 SmartThings CLI를 준비하세요. 로그인 화면이 나오면 Station이 등록된 Samsung 계정으로 로그인합니다.

```sh
npm install -g @smartthings/cli
```

처음 설치하는 채널이라면 채널을 만들고 Station을 등록합니다. 등록할 때 같은 채널과 Station을 선택하세요.

```sh
smartthings edge:channels:create
smartthings edge:channels:enroll
```

저장소 루트에서 실행하면 드라이버를 패키징해 업로드하고, 선택한 채널에 할당한 뒤 허브에 설치합니다.

```sh
./install.sh --install
```

ZIP만 만들려면 다음 명령을 실행하세요.

```sh
./install.sh --build-only ./cvnet-edge-driver.zip
```

설치 후 앱에서 **기기 추가 → 주변 기기 검색**을 실행하고, 생성된 **CVnet EW-11 Bridge**의 설정에 EW-11 IP 및 포트를 입력합니다. TCP 연결과 재시도, RX/TX Hex, 파싱 결과는 `smartthings edge:drivers:logcat DRIVER_ID`에서 확인할 수 있습니다.

로컬 프로토콜 및 모의 TCP 검증은 Lua 5.3 이상에서 `lua tests/smoke.lua`로 실행합니다.
