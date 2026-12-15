<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Retouch 아이콘">
</p>

<h1 align="center">Retouch</h1>

<p align="center">
  AI 에이전트를 트랙패드에서 손으로 다루는 macOS 앱<br>
  jitouch의 멀티터치 제스처도 오늘의 macOS에 맞게 새로 만들었습니다
</p>

<p align="center">
  <a href="https://github.com/maesil-9/retouch/releases/latest"><b>최신 버전 내려받기</b></a>
  · <code>brew install --cask maesil-9/tap/retouch</code><br>
  macOS 14 이상 · Apple 실리콘과 Intel · 무료, 오픈 소스
</p>

[English](README.md) | **한국어**

https://github.com/user-attachments/assets/97f1968e-001e-4816-86f2-a5f12113b13c

Retouch는 맥에서 일하는 AI 에이전트를 사람이 트랙패드로 직접 다루게 합니다.

- **멈추기.** 손바닥으로 트랙패드를 덮습니다. 에이전트 입력이 바로 막히고, 화면 가장자리가 붉어지고, 에이전트가 방금 한 일이 보입니다.
- **승인과 거부.** 에이전트가 허락을 구하면 트랙패드에 ✓나 X를 그립니다. 트랙패드에 닿은 손이나 Touch ID만 인정합니다. 에이전트가 만든 클릭이나 키 입력으로는 아무것도 승인할 수 없습니다.
- **가리키고 묻기.** 화면의 무엇이든 세 손가락으로 길게 눌러 Claude Code에 넘깁니다. ?를 그리면 에이전트를 불러 물어볼 수 있습니다.
- **지켜보기.** 네 손가락으로 누르면 에이전트의 커서 궤적과 단계가 보입니다. 에이전트가 사람을 기다리거나 할 일을 마치면 트랙패드 진동으로 알립니다.

Claude Code, Codex CLI, Grok Build, Antigravity CLI는 단추 하나로 연결합니다. 마우스와 키보드를 대신 움직이는 컴퓨터 사용 에이전트(Claude, ChatGPT 등)도 멈출 수 있습니다.

Retouch는 [jitouch](https://github.com/JitouchApp/Jitouch)를 오늘의 macOS에 맞게 처음부터 새로 만든 앱이기도 합니다. jitouch의 기본 제스처를 트랙패드와 Magic Mouse에 옮기고, Magic Trackpad를 지원합니다.

앱은 시스템 언어(한국어, 영어)를 따르고, 설정 > 일반 > 언어에서 바꿀 수 있습니다.

<p align="center">
  <img src="docs/images/settings-agent.png" width="720" alt="설정의 에이전트 화면">
</p>

## 설치

### Homebrew

```bash
brew install --cask maesil-9/tap/retouch
```

설치한 뒤 응용 프로그램 폴더에서 Retouch를 열고, 첫 실행 안내(아래 4단계)를 따릅니다.

### 내려받기

1. [Releases](https://github.com/maesil-9/retouch/releases/latest)에서 `Retouch-<버전>.dmg`를 내려받습니다.
2. DMG를 열고, Retouch를 오른쪽 응용 프로그램 폴더로 끌어다 놓습니다.

   <img src="docs/images/install.png" width="520" alt="DMG 설치 창">

3. 응용 프로그램 폴더에서 Retouch를 엽니다.
4. 첫 실행 안내를 따릅니다.
   - **손쉬운 사용 허용.** 필요한 권한은 이것 하나입니다. 안내의 단추를 누르면 시스템 설정이 열리고, 거기서 Retouch를 켭니다.
   - **로그인할 때 열기.** 켜 두면 로그인할 때 Retouch도 함께 켜집니다.
   - **트랙패드 설정 점검.** macOS 제스처와 겹치는 것을 알려 줍니다.
   - **연습해 보기.**

   <img src="docs/images/onboarding.png" width="520" alt="첫 실행 안내">

설치가 끝나면 메뉴 막대에 Retouch 아이콘(손 모양)이 생깁니다. 이 메뉴에서 제스처를 켜고 끄고, 1시간 동안 일시 정지하고, 에이전트를 멈추고, 터치 시각화와 설정을 열고, Retouch를 끕니다.

**업데이트.** Homebrew로 설치했다면 `brew upgrade --cask retouch`를 실행하고 Retouch를 다시 엽니다. 아니면 메뉴 막대 아이콘 > Retouch 끄기로 끈 뒤, 새 DMG로 같은 방법으로 덮어쓰고 다시 엽니다. 설정은 그대로 남습니다.

## AI 에이전트

AI 에이전트가 일하는 동안 사람이 트랙패드로 바로 끼어들 수 있게 합니다. 화면을 조작하는 컴퓨터 사용 에이전트(Claude, ChatGPT 등)에도, 명령을 실행하는 Claude Code 같은 코딩 에이전트에도 씁니다.

| 제스처 | 하는 일 |
|---|---|
| 손바닥으로 트랙패드 덮기 (또는 ⌃⌥⌘.) | **멈추기.** 에이전트 입력을 막고, 화면 가장자리가 붉어지고, 확인된 에이전트 프로세스를 잠시 세웁니다 |
| ✓ 그리기 (또는 Touch ID) | **풀기, 승인.** 멈춤을 풀거나, 화면 가운데 뜬 승인 요청(에이전트의 권한 확인 포함)을 받아들입니다 |
| X 그리기 | **거부.** 승인 요청을 거절합니다 |
| 커서를 대상 위에 두고 세 손가락으로 1.2초 누르기 | **이거.** 가리킨 것을 에이전트가 30초 안에 가져갈 수 있게 합니다. 채널을 켠 Claude Code 세션에는 바로 보냅니다 |
| ? 그리기 | **물어보기.** 에이전트 앱을 앞으로 가져옵니다 |
| 네 손가락으로 0.5초 누르기 | **지켜보기.** 에이전트의 커서 궤적과 단계를 화면에 띄웁니다 |

멈춤은 손바닥, 메뉴, 단축키, 명령줄 어디서든 걸 수 있습니다. 맥북 내장 트랙패드는 키보드 바로 아래라 타이핑하는 손바닥이 닿기 쉬워서, 손바닥만으로는 멈추지 않고 손가락까지 편 손 전체로 0.5초 덮어야 멈춥니다. 풀기는 사람이 트랙패드에 그린 ✓나 Touch ID로만 됩니다. 에이전트가 합성한 클릭이나 키 입력으로는 풀 수 없습니다.

멈추면 화면에 마지막으로 재개한 뒤 에이전트가 한 일(도구 호출, 클릭, 키 입력)을 보여 줍니다. 에이전트가 마지막으로 누른 곳(주황 고리)과, 그 뒤 포인터만 옮겨 두고 아직 누르지 않은 곳(초록 점선 고리)도 10초 동안 표시해, 이미 눌렀는지 누르기 전에 멈췄는지 바로 알 수 있습니다.

**Claude Code와 연결.** 설정 > 에이전트의 Claude Code 줄에서 '연결'을 누르면 Claude Code 설정에 훅과 MCP 서버를 넣습니다.

- 멈춤 중에는 Claude Code의 도구 호출을 막습니다.
- Claude Code가 명령 실행이나 파일 편집의 권한을 물으면, 그 요청이 확인 창과 함께 화면 가운데 승인 패널에도 뜹니다. ✓를 그리면 허용, X를 그리면 거부합니다. Claude Code 창에서 답해도 되고, 60초가 지나면 패널만 내려갑니다. 설정 > 에이전트에서 끌 수 있습니다.
- 허용 목록(`Bash(npm test:*)` 같은 패턴)에 맞는 호출은 승인 패널에 뜹니다. ✓로 허용하고, X나 60초 경과로 거부합니다. 패널의 '같은 요청은 다시 묻지 않기'를 누르고 ✓를 그리면, 10분 동안 같은 요청은 다시 묻지 않습니다.
- Claude Code가 사람을 기다리거나 할 일을 마치면 트랙패드 진동, 커서 옆 알림, 메뉴 막대 아이콘으로 알립니다.

**실행 중인 세션에 바로 보내기 (실험).** Claude Code를 아래처럼 시작하면 '이거'로 가리킨 것이 그 세션에 바로 들어갑니다. 설정에서 켜면 물어보기도 그 세션으로 보냅니다. Claude Code 채널은 연구용 미리 보기 기능이라 바뀔 수 있습니다.

```bash
claude --dangerously-load-development-channels server:retouch
```

**다른 에이전트.** Codex CLI, Grok Build(옛 Cursor), Antigravity CLI도 설정 > 에이전트에서 단추 하나로 연결합니다. 멈춤 중 도구 호출을 막고, 허용 목록에 맞는 셸 명령을 트랙패드로 승인하고, 할 일을 마치면 알립니다. Codex CLI는 연결한 뒤 `/hooks`에서 Retouch 훅을 믿음으로 표시해야 동작합니다. Grok Build는 데스크톱 앱의 에이전트에 연결하며, 터미널 앱(`grok`)은 다루지 않습니다.

> **한계.** Retouch는 실수하거나 화면을 잘못 읽은 에이전트를 사람이 즉시 세우는 안전장치입니다. 같은 사용자 계정에서 셸을 쥔 채 작정하고 우회하는 프로그램을 가두는 보안 경계는 아닙니다. 믿을 수 없는 에이전트는 다른 macOS 사용자, VM, 샌드박스에서 돌리세요.

브라우저 확장형 에이전트, 원격 VM 에이전트, 접근성 API로 직접 조작하는 에이전트는 입력 경로를 거치지 않으므로 Retouch가 멈출 수 없습니다.

## 제스처

Retouch의 기본 제스처는 jitouch에서 왔습니다. 모든 제스처는 설정에서 켜고 끄거나 다른 동작으로 바꿀 수 있습니다. 앱마다 다르게 정할 수도 있습니다.

<p align="center">
  <img src="docs/images/settings-trackpad.png" width="720" alt="설정의 트랙패드 화면">
</p>

### 트랙패드

| 제스처 | 기본 동작 |
|---|---|
| 한 손가락을 올려둔 채, 그 오른쪽을 다른 손가락으로 탭 | 다음 탭 |
| 한 손가락을 올려둔 채, 그 왼쪽을 탭 | 이전 탭 |
| 커서를 링크에 두고 세 손가락으로 빠르게 탭 | 링크를 새 탭에서 열기 |
| 검지를 올린 채 중지와 약지를 아래로 밀기 | 탭 닫기 |
| 검지를 올린 채 중지와 약지를 위로 밀기 | 닫은 탭 다시 열기 |
| 중지와 약지를 올린 채 검지로 두 번 탭 | 새로고침 |
| 검지, 중지, 약지, 새끼 순서로 닿은 뒤 함께 떼기 | 최소화 |
| 새끼, 약지, 중지, 검지 순서로 닿은 뒤 함께 떼기 | 확대 |
| 커서를 창 위에 두고 검지를 올린 채 중지를 아래로 밀기 | 창 이동과 크기 조절 |
| 검지로 누른 채 중지와 약지를 아래로 밀기 | 앱 종료 (기본으로 꺼짐) |
| 네 손가락으로 동시에 탭 | (비어 있음, 직접 정하기) |

### 문자 그리기

검지와 약지 두 손가락으로 트랙패드에 글자나 획을 그립니다. A부터 Z까지 그릴 수 있고, 기본으로 켜진 것은 다음과 같습니다.

| 그리기 | 기본 동작 |
|---|---|
| B | 기본 브라우저 실행 |
| F | Finder 실행 |
| N | 새로 만들기 |
| O | 열기 |
| S | 저장 |
| T | 새 탭 |
| 위로 긋기, 아래로 긋기 | 복사, 붙여넣기 |
| 왼쪽 아래에서 오른쪽 위로 긋기 | 창 최대화 |
| 오른쪽 위에서 왼쪽 아래로 긋기 | 창 최대화 해제 |
| 왼쪽으로 긋기, 오른쪽으로 긋기 | 창을 왼쪽 절반으로, 오른쪽 절반으로 |

<details>
<summary><b>Magic Mouse</b></summary>

| 제스처 | 기본 동작 |
|---|---|
| 중지를 올린 채 검지로 그 가까이를 탭 | 다음 탭 |
| 중지를 올린 채 검지로 멀리 탭 | 이전 탭 |
| 중지를 올린 채 검지를 살짝 구부려 가운데를 클릭 | 링크를 새 탭에서 열기 |
| 중지를 올린 채 검지를 왼쪽으로 밀기 | 탭 닫기 |
| 중지를 올린 채 검지를 오른쪽으로 밀기 | 새로고침 |
| 검지를 올린 채 중지를 왼쪽으로 밀기 | 최소화 |
| 검지를 올린 채 중지를 오른쪽으로 밀기 | 확대 |
| 커서를 창 위에 두고 검지와 중지를 양쪽 모서리에 올려 이동 | 창 이동 (한 손가락을 들면 크기 조절) |
| 검지, 중지, 약지로 위로 밀기 | 데스크톱 보기 |
| 검지, 중지, 약지로 아래로 밀기 | Mission Control |
| 중지와 약지를 올린 채 검지를 왼쪽으로 밀고, 떼기 전에 멈추기 | 왼쪽 스페이스로 |
| 중지와 약지를 올린 채 검지를 오른쪽으로 밀고, 떼기 전에 멈추기 | 오른쪽 스페이스로 |

Safari 전용인 빠른 탭 전환과 커서 위 탭 선택은 실험 기능이라 기본으로 꺼져 있습니다.

</details>

## 끄기와 지우기

- **기본 제스처만 끄기.** 메뉴 막대 아이콘 > 제스처 켜기를 끕니다. 에이전트 안전 기능은 그대로 동작합니다.
- **모두 끄기.** 메뉴 막대 아이콘 > Retouch 끄기(⌘Q)를 누릅니다. 에이전트 안전 기능이 켜져 있으면 30초 안에 트랙패드에 ✓를 그려 확인합니다. 다시 켜려면 Retouch 앱을 엽니다.
- **메뉴 막대 아이콘이 안 보일 때.** 노치에 가렸거나 시스템 설정 > 메뉴 막대에서 꺼져 있을 수 있습니다. 응용 프로그램 폴더에서 Retouch를 열면 설정 창이 뜨고, 일반 > Retouch 끄기로 끌 수 있습니다.
- **지우기.**
  1. Retouch를 끕니다.
  2. 응용 프로그램 폴더에서 휴지통으로 옮깁니다. 로그인 항목도 함께 사라집니다.
  3. 시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용에서 Retouch를 지웁니다.
  4. 설정과 기록까지 지우려면 `~/Library/Application Support/Retouch`와 `~/Library/Logs/Retouch`를 지웁니다.

  Homebrew로 설치했다면 `brew uninstall --cask retouch`가 1, 2단계를 대신합니다. `--zap`을 붙이면 4단계까지 합니다.

Retouch는 네트워크에 연결하지 않습니다. 설정과 기록은 모두 이 맥에만 남습니다.

## 직접 빌드하기

Xcode 27의 Swift 6.4로 빌드하고 시험합니다.

```bash
git clone https://github.com/maesil-9/retouch.git
cd retouch
swift build
swift test
scripts/build-app.sh
```

`scripts/build-app.sh`는 `build/Retouch.app`을 만듭니다.

모듈 구성, 녹화로 하는 시험, 코어를 안전하게 띄워 보는 방법, 배포판을 만드는 절차는 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)에 있습니다.

## 문제 알리기와 기여

- 버그와 제안은 [Issues](https://github.com/maesil-9/retouch/issues)에 남겨 주세요. macOS 버전, 기기(내장 트랙패드, Magic Trackpad, Magic Mouse), Retouch 버전(설정 > 일반)을 함께 적어 주면 도움이 됩니다.
- 보안 문제는 공개 이슈 대신 저장소의 Security 탭에서 비공개로 알려 주세요.
- 풀 리퀘스트를 보내기 전에 [CONTRIBUTING.md](CONTRIBUTING.md)를 읽어 주세요. 보낸 코드는 이 저장소와 같은 GPL-3.0-or-later로 배포되는 데 동의하는 것으로 봅니다.

## 감사의 말

- [jitouch](https://github.com/JitouchApp/Jitouch): Supasorn Suwajanakorn과 Sukolsak Sakshuwong이 만들었습니다. Retouch의 기본 제스처는 jitouch에서 왔습니다. Retouch는 jitouch 저자들과 관계가 없습니다.
- 문자 인식은 Vatavu, Anthony, Wobbrock의 [$P 점구름 인식기](https://depts.washington.edu/acelab/proj/dollar/pdollar.html)를 바탕으로 합니다.

## 라이선스

Copyright © 2026 Green Balloon

[GNU General Public License 3판 이상](LICENSE)(GPL-3.0-or-later)으로 배포합니다. 저작권 고지는 [NOTICE](NOTICE)에 있습니다.
