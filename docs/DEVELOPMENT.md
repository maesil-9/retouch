# 개발 안내

Retouch를 고치거나 배포판을 만들 때 필요한 것을 모았습니다.

## 구성

| 모듈 | 하는 일 |
|---|---|
| `CMultitouch` | 비공개 MultitouchSupport를 dlopen으로 연다. 비공개 API는 여기와 `TouchKit`에만 있다 |
| `TouchKit` | 장치 열기, 연결과 해제, 절전 복귀. 같은 기기는 일련번호(해시)로 알아본다 |
| `GestureEngine` | 순수 Swift 6. 접촉 추적, 인식기, 중재, 녹화(.mtrec)와 재생 |
| `CharacterRecognizer` | 순수 Swift 6. 한 획 $P 인식기 (A–Z, 획, ✓ ✗ ? □) |
| `RetouchConfig` | 설정 스키마, 저장과 감시, 안전 설정 확인, 단축키 |
| `EventGate` | 주석 세션 위치의 능동 이벤트 탭. 클릭 붙잡기와 돌려보내기, 스크롤 막기, 멈춤, 사람 우선, 울타리 |
| `ActionKit` | 의미 동작을 앱별 키로 번역, 창 조작(AX), Mission Control, 앱과 URL 실행 |
| `AgentBridge` | Claude Code 훅과 MCP 연동, 허용 목록, 비밀 가리기, 해시 체인 감사 기록 |
| `RetouchCoreKit` | 코어 본체. XPC 서비스, 승인 줄, 멈춤과 재개, 화면 위 표시(HUD, 궤적, 승인 패널, 테두리, 지켜보기, 이거) |
| `RetouchCore` | 로그인 항목(LaunchAgent)으로 도는 코어 실행 파일. 실패로 끝나면 launchd가 다시 띄우고, 메뉴에서 끄면 꺼진 채로 있다 |
| `RetouchApp` | 메뉴 막대 앱. 코어가 도는 동안 코어가 띄워 둔다. 설정, 첫 실행 안내, 터치 시각화, Retouch 끄기. 권한이 필요 없다 |
| `retouch` | 명령줄 도구. 훅, MCP 서버, 상태, 멈추기, 설치 |
| `mtrecord` | 개발 도구. 원시 터치 녹화와 엔진 재생 |

코어와 앱은 한 번들 안의 두 프로세스입니다. 승인 패널과 멈춤 테두리는 코어가 직접 그리므로 메뉴 막대 앱이 죽어 있어도 보입니다.

## 빌드

```bash
swift build
swift test
scripts/build-app.sh          # build/Retouch.app 조립과 서명. Developer ID, Apple Development, 임시 서명 순서로 고른다
```

임시(ad hoc) 서명한 앱은 다시 빌드할 때마다 손쉬운 사용 권한을 새로 줘야 할 수 있습니다.

## 화면 문자열과 번역

화면 문자열은 한국어로 쓰고, SwiftUI 문자열 리터럴이나 `String(localized:)`로 둡니다. 한국어 원문이 곧 키이고, 영어 번역은 `Resources/Localizable.xcstrings`에 있습니다. 앱, 코어, 명령줄 도구가 한 번들의 이 카탈로그를 함께 씁니다.

```bash
scripts/l10n.sh            # 소스에서 문자열을 뽑아 카탈로그에 맞춘다. 새 문자열은 번역이 빈 채로 들어간다
scripts/l10n.sh --check    # 영어 번역이 빠진 문자열이 있으면 실패
```

번역은 Xcode에서 카탈로그를 열어 채우거나 JSON을 직접 고칩니다. 로그, 감사 기록 값, 멈춤 이유 값처럼 동작을 가르는 문자열과, 에이전트에게 주는 MCP 도구 설명은 번역하지 않습니다. 언어는 시스템 설정을 따르고, 설정 > 일반 > 언어에서 고르면 번들의 `AppleLanguages`에 적습니다.

## 배포판 만들기

Developer ID 인증서와 App Store Connect API 키가 있어야 합니다. 버전은 `VERSION`, 빌드 번호는 `BUILD`로 정합니다.

```bash
swift scripts/art/make-art.swift Resources /tmp/retouch-art   # 앱 아이콘과 DMG 배경을 코드로 그린다 (바꿀 때만)
UNIVERSAL=1 VERSION=1.0.12 BUILD=17 scripts/build-app.sh       # arm64 + x86_64, 디버그 기호는 build/dSYMs로 빼고 지운다
scripts/notarize.sh app                                        # 앱 공증과 스테이플
IDENTITY="Developer ID Application" scripts/make-dmg.sh        # 끌어다 놓는 설치 창이 있는 DMG
scripts/notarize.sh dmg                                        # DMG 공증과 스테이플
scripts/package-release.sh                                     # dist/<버전>/: DMG, 설치 안내, 라이선스, 소스, SHA-256
```

공증 자격 증명은 App Store Connect 팀 API 키를 키체인 프로필 `retouch-notary`로 한 번 저장해 둡니다 (`scripts/notarize.sh` 머리말). DMG 창 배치는 Finder를 띄우지 않고 `scripts/dmg_layout.py`가 `.DS_Store`를 직접 씁니다.

내기 전에 확인할 것:

- 내려받은 것처럼 격리 속성을 붙인 DMG와 그 안의 앱을 `spctl -a -vv`가 "Notarized Developer ID"로 받아들이는지
- DMG와 소스 묶음에 빌드한 맥의 사용자 이름이나 경로가 없는지
- 소스 묶음만 풀어서 `swift build`와 `swift test`가 통과하는지

그다음 `CHANGELOG.md`를 고치고, 태그(`v1.0.3` 꼴)를 달고, `dist/<버전>/`의 DMG, 소스 묶음, `SHA256SUMS.txt`를 GitHub 릴리스에 올립니다.

릴리스를 올린 뒤 [maesil-9/homebrew-tap](https://github.com/maesil-9/homebrew-tap)의 `Casks/retouch.rb`에서 `version`과 `sha256`(`SHA256SUMS.txt`의 DMG 값)을 바꿔 푸시합니다. `brew livecheck --cask maesil-9/tap/retouch`가 새 버전을 알아보는지, `brew fetch --cask maesil-9/tap/retouch`가 해시 검사를 통과하는지 확인합니다.

## 시험

`swift test`는 다음을 돌립니다.

- `Recordings/positive`: M0 손 시험에서 잘라 낸 실제 터치 녹화. 기대한 제스처가 그 순서와 시각으로 나와야 한다
- `Recordings/negative`: 평소 사용 녹화. 제스처가 하나도 나오면 안 된다
- `Recordings/strokes`: 실기기에서 손으로 그린 획. 기대한 문자로 인식되어야 한다
- 합성 터치로 만든 인식기별 시험, 설정과 안전 확인, 문자 인식, EventGate 판단, 세울 프로세스 고르기, 훅과 MCP, 허용 목록, 감사 기록

새 녹화는 `mtrecord record --expect trackpad.oneFix.tapRight --seconds 10` 또는 시각화 창의 녹화 단추로 만들고, `mtrecord replay 파일`로 엔진 결과를 봅니다.

## 코어를 안전하게 시험하기

```bash
RETOUCH_STDERR=1 .build/debug/RetouchCore --dry-run --no-gate --no-xpc
```

이벤트 탭을 켠 실기기 시험은 실제 설정을 건드리지 않게 시험용 폴더와 자동 종료를 함께 씁니다. 터미널에서 띄우면 그 터미널 앱의 손쉬운 사용 권한을 물려받습니다.

```bash
RETOUCH_STDERR=1 .build/debug/RetouchCore --no-xpc --home /tmp/retouch-live --exit-after 600
```

시험용 폴더의 설정에서 `advanced.debugLogging`을 켜면 그린 획과 인식 결과가 `Library/Logs/Retouch/strokes.jsonl`에 남습니다. `mtrecord replay 파일 --hints`는 녹화를 돌리며 EventGate에 넘기는 힌트가 켜지고 꺼지는 순간을 보여 줍니다.

`--dry-run`은 관찰만 합니다. 이벤트를 막지 않고, 동작을 보내지 않고, 프로세스를 세우지 않고, 화면에 아무것도 그리지 않습니다. `--no-gate`는 이벤트 탭을 만들지 않고, `--no-xpc`는 Mach 서비스를 열지 않습니다.

## 안전 규칙 (요약)

- 멈추기는 손바닥, 메뉴, 단축키(⌃⌥⌘.), 명령줄 어디서든 됩니다. 풀기는 원시 접촉으로 그린 ✓나 Touch ID로만 됩니다.
- 멈춤 중에는 사람(PID 0)이 아닌 모든 입력을 막고, 눌린 채인 합성 키와 버튼을 놓습니다. 확인된 에이전트 프로세스를 SIGSTOP으로 세우고, 훅은 모든 도구 호출을 거부합니다. 터미널에서 도는 에이전트는 본체 대신 자손만 세웁니다. 본체를 세우면 셸이 작업을 백그라운드로 돌리기 때문입니다.
- 멈춤 상태는 파일에 남아 코어가 다시 떠도 유지됩니다. 코어에 닿지 못한 훅은 이 파일을 읽어 판단합니다.
- 승인은 허용 목록(`Bash(npm test:*)` 같은 패턴)에 맞는 호출만 받습니다. 한 번에 하나씩 화면 가운데 패널에 띄우고, 패널이 뜬 뒤 1초가 지나 그리기 시작한 ✓만 받습니다. 60초가 지나면 거부합니다.
- 에이전트 설정과 앱 실행, URL, 단축어, AppleScript 동작은 설정 파일을 고쳐도 사람이 ✓로 확인하기 전에는 적용되지 않습니다.
- 명령줄 도구와 MCP에는 풀기, 승인, 동작 실행 통로가 없습니다.

## 한계

브라우저 확장형 에이전트, 원격 VM 에이전트, 접근성 API로 직접 조작하는 에이전트는 입력 경로를 거치지 않아 EventGate로 멈출 수 없습니다. 가상 HID 드라이버(Karabiner 등)와 마우스 키는 사람 입력(PID 0)으로 보입니다. 보안 입력이 켜져 있으면 그동안 키보드 이벤트를 볼 수 없어 프로세스 정지로 멈춤을 유지합니다.

## 실기기 확인이 부족한 부분

Claude Code 훅으로 실제 도구 호출을 막는 것, 에이전트 프로세스 정지, Magic Mouse, 절전 복귀는 실기기에서 충분히 시험하지 못했습니다. 이 부분을 고칠 때는 실기기에서 함께 확인해 주세요.
