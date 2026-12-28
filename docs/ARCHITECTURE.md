# AgentDeck 구조와 자세한 동작

README 는 쓰는 사람용 요약이고, 여기는 만드는 사람용 자세한 설명이다(동작 규칙·실측·한계·시험 명령).

## 구조

```
AgentDeck.app/Contents/MacOS/
  AgentDeck           화면 앱(AppKit + SwiftUI). 목록·탭·분할·도구 창·편집기
  AgentDeckDaemon     세션 데몬(PTY 를 붙잡음) + hook 처리(hook / codex-hook / unhook) + 진단(ctl) + 명령줄(cli = agentdeck)
  ClaudeTermDaemon    → AgentDeckDaemon 심볼릭 링크(예전 이름 — 이미 떠 있던 claude 세션의 hook 용, 아래 "이름과 예전 판 이어받기")
```
- `Contents/Helpers/agentdeck` 는 `../MacOS/AgentDeckDaemon` 으로 가는 상대 링크다(이름이 agentdeck 로 불리면 `cli` 로 동작 — 아래 "칸 사이 오케스트레이션").

- 묶음 ID `dev.agentdeck.app`, 데이터 `~/Library/Application Support/AgentDeck`, 환경 변수 `AGENTDECK_*`. 0.3 까지의 안쪽 이름에서 바꿨다(아래).
- 앱 ↔ 데몬: 유닉스 소켓(`term/daemon.sock`)으로 짧은 메시지(`Sources/TermWire`). 데몬은 앱이 **launchd 작업**으로 띄워(아래 "데몬 띄우기")
  앱의 coalition 밖에 있으므로 앱이 끝나도·강제 종료돼도 남는다(setsid 만으로는 부족하다 — 아래).
  앱은 정한 데이터 위치를 `AgentDeckDaemon --root <폴더>` 로 넘긴다(셸 환경에 남지 않게 인자로).
- Claude Code·Codex hook → 데몬 실행 파일이 세션 기록 파일(`sessions/<세션>.json`, `codex-sessions/`)에 적고, 앱은 2초마다 목록을 다시 만들며 읽는다.
- 소스: `Sources/AgentDeck`(앱), `Sources/AgentDeckDaemon`(데몬), `Sources/TermWire`(앱↔데몬 메시지·데이터 위치 `DataLocation`·환경 변수 `AgentDeckEnv`),
  `Sources/TermLayout`(탭·분할·되살리기 정보, 작업 트리 읽기, 도구 창 배치), `Sources/EditorCore`(편집기의 화면 없는 부분: 줄 diff·줄 끝·바이너리 판별·
  안전한 저장·글자 색 훑기·선언 찾기·이름 맞추기·이동 기록), `Sources/SessionCore`(hook 처리·hook 설치/제거·세션 기록·대화 파일 읽기·프로세스 정보·업데이트 확인),
  `Sources/CPTY`(forkpty), `Vendor/SwiftTerm`(고친 터미널 엔진, `PATCHES.md`).
- 데이터(`~/Library/Application Support/AgentDeck/`, `AGENTDECK_HOME` 으로 바꿈): `sessions/`(Claude 세션 기록), `codex-sessions/`,
  `term/`(소켓·로그·`layout.json`·`names.json`·`spaces.json`·`ui.json`·`launch.json`·`codex-bindings.json`·`update-check.json`·`seen.json`·`requests/`(agentdeck 명령의 앱 요청)·`bin/`(칸 PATH 의 abx·agentdeck), `AGENTDECK_TERM_HOME` 으로 바꿈).
- 새 버전 확인: 켤 때·앞으로 나올 때·떠 있는 동안 한 시간마다, 마지막 확인(`term/update-check.json`)에서 6시간이 지났을 때만 백그라운드에서
  `gh release view --repo <저장소> --json tagName,url`(저장소는 `UpdateCheck.repository`). gh 가 없거나 로그인·권한이 없거나 오프라인이면 조용히 넘어간다.
  새 버전은 상태 줄에 뜨고, 그 버전을 처음 봤을 때 한 번 macOS 알림(ID `update`, 누르면 업데이트 창)도 보낸다. 보낸 태그는 같은 파일의 `announced`
  (예전 파일엔 없음 = 아직 안 보냄). 시험: `AGENTDECK_FAKE_LATEST=vx.y.z` 면 디버그 출력에 `update-notify <태그>`, `AGENTDECK_NO_NOTIFY=1` 이면 보내지 않는다.
- 지금 업데이트(0.11.1): 업데이트 창의 첫 단추와 새 버전 알림의 단추(알림 범주 `update`, 동작 `install-update` — 배너에 마우스를 올리면 보인다)가
  `TermModel.installUpdate` 를 부른다. 새 탭(데몬 화면)에 `UpdateCheck.selfUpdateCommand` — `/bin/bash -o pipefail -c '<gh> api …/install.sh … | /bin/bash' && exit` — 를 넣는다.
  그 셸은 데몬이 붙잡으므로 설치 스크립트가 앱을 끄고(osascript quit) 바꿔 끼운 뒤 새 앱을 여는 동안에도 이어지고, 성공하면 탭이 닫히고, 실패하면 탭에 이유가 남는다.
  따로 launchd 작업을 만들지 않는다(앱이 띄운 자식은 앱의 coalition 에 남아 앱과 함께 끝날 수 있다 — 아래 "데몬 띄우기"). 저장 안 한 편집기는 먼저 묻는다.
  설치 스크립트가 바꾸는 곳(`/Applications`·`~/Applications`, 시험은 `AGENTDECK_APPS_DIR`)에 있는 앱만 단추를 보인다(`UpdateCheck.isInstalledLocation` — dist·작업 트리 빌드는 예전처럼 명령 복사).
  시험 명령 `update-install`(같은 길, 디버그 출력 `update-install <명령>`).

## 이름과 예전 판 이어받기

0.3 까지는 표시 이름만 AgentDeck 이고 안쪽은 예전 이름이었다. 지금은 모두 AgentDeck 이고, 예전 이름은 읽기만 이어 간다.

| 무엇 | 지금 | 예전(계속 읽음) |
|---|---|---|
| 실행 파일 | `AgentDeck`·`AgentDeckDaemon` | `ClaudeTerm`·`ClaudeTermDaemon`(번들에 링크로 남김) |
| 묶음 ID | `dev.agentdeck.app` | `dev.claude-sessions.term`(설치 스크립트가 끄기·지우기에 씀) |
| 데이터 | `~/Library/Application Support/AgentDeck` | `…/ClaudeSessions`(옮긴 뒤 `MIGRATED_TO` 표식만) |
| 데이터 위치 변수 | `AGENTDECK_HOME`·`AGENTDECK_TERM_HOME` | `CLAUDE_SESSIONS_HOME`·`CLAUDE_TERM_HOME` |
| 화면 ID(셸 환경) | `AGENTDECK_PANE` | `CLAUDE_SESSIONS_PANE`(예전 데몬이 띄운 셸) |
| 시험 변수 | `AGENTDECK_<이름>` | `CLAUDE_TERM_<이름>` |
| 셸의 `TERM_PROGRAM` | `AgentDeck` | `ClaudeTerm` |
| hook 명령 | `…/AgentDeckDaemon" hook` | `…/ClaudeTermDaemon" hook`(가드 있음·없음), `…/ClaudeSessions" hook` → "갱신하기" 대상, 연결 해제 때 함께 뺌 |
| 디버그 알림 | `dev.agentdeck.debug` | — |
| 설정 백업 | `*.agentdeck-backup-<시각>` | `*.claudeterm-backup-*`(지우지 않음) |

데이터 위치(`TermWire/DataLocation`). 예전 데몬(그 안의 셸·claude)을 끊지 않으려고 이렇게 정한다:

| 새 데몬 | 예전 데몬 | 예전 폴더에 데이터 | 표식 | 앱이 켤 때 | hook·ctl 이 적는 곳 |
|---|---|---|---|---|---|
| 살아 있음 | (무엇이든) | | | 새 위치 | 새 위치 |
| 없음 | 살아 있음 | | | **예전 데몬에 붙음**(legacy, 새 데몬 안 띄움) | 예전 폴더 |
| 없음 | 없음 | 있음 | 없음 | **옮긴 뒤** 새 위치 | 예전 폴더(곧 함께 옮겨짐) |
| 없음 | 없음 | 있음 | 있음 | 새 위치(다시 옮기지 않음) | 새 위치 |
| 없음 | 없음 | 없음 | | 새 위치(처음 설치) | 새 위치 |

- 환경 변수(`AGENTDECK_HOME`, 예전 `CLAUDE_SESSIONS_HOME`)가 있으면 늘 그 위치이고 옮기지 않는다(개발·시험).
- "데몬이 살아 있음" = `term/daemon.pid` 의 프로세스가 이 앱의 데몬 실행 파일(새·예전 이름)이거나 `term/daemon.sock` 에 붙을 수 있음.
  재부팅 뒤 PID 가 다른 프로그램에 다시 쓰여도, 소켓 파일만 남아도 속지 않는다. 잠깐 소켓이 안 받아도 살아 있는 데몬의 폴더를 옮기지 않는다.
- 옮기기: 새 폴더가 없으면 폴더째 이름 바꾸기(같은 볼륨이라 한 번에), 있으면 없는 항목만 옮기고(폴더는 안으로 합침) 겹치는 파일은 예전 폴더에 남긴다.
  지우는 것은 없다. 끝나면 예전 폴더에 `MIGRATED_TO`(새 위치·시각). 결과는 새 `term/daemon.log` 에 한 줄. 실패하면 예전 폴더를 데이터 위치로 삼아
  이 앱의 데몬을 거기서 띄우고(상태 줄에 오류), 다음에 켤 때 다시 시도한다.
- 하나씩 옮기다 일부가 실패하면(권한 등 — 겹침과 다르다) `MIGRATED_TO` 를 남기지 않고 남은 항목 기록을 예전 폴더의 `MIGRATION_PENDING` 과 새 위치의 `term/migration-pending.json` 둘 다에 남긴다
  (예전 폴더가 읽기 전용이어도 다시 시도하게. 둘 다 못 쓰면 기록에 남기고 이번 실행 동안 알림만 보인다).
  새 위치가 기준이 되고(hook·ctl 도 새 위치에 적는다), 실패한 항목마다 `term/daemon.log` 에 한 줄, 상태 줄에
  "데이터 옮기기 일부 실패 — 다음 실행 때 다시 시도합니다"(풍선 도움말에 항목·기록 위치). 다음에 켤 때 예전 데몬이 없으면
  (새 데몬이 돌고 있어도) 남은 항목만 다시 옮기고, 다 옮기면 `MIGRATED_TO` 를 남기고 두 기록을 지운다.
- legacy 동안: 상태 줄에 "예전 데몬에서 실행 중 — 재시작(또는 재부팅) 시 새 위치로 옮깁니다"와 **지금 옮기기…**(앱 메뉴에도).
  새 탭은 예전 데몬에 만들어진다. 예전 데몬이 끝나면(앱이 다시 붙으려다 알게 됨) 그 자리에서 옮기고 새 데몬을 띄운다.
- 지금 옮기기: 확인 창(열린 셸·claude 가 멈춘다는 경고) → 배치를 저장하고 앱의 연결을 먼저 끊음(끄는 동안 오는 목록으로 화면이 배치에서 빠지지 않게)
  → 소켓으로 화면마다 kill(끊김 신호, 3초 뒤 강제) → 화면이 다 끝나면 `daemon.pid` 가 이 앱의 데몬 실행 파일일 때만 SIGTERM(안 끝나면 SIGKILL)
  → 1초 기다려 끝나며 도는 hook 이 예전 폴더에 다 적게 → 옮기기 → 새 데몬. 데몬 ID 가 바뀌었으니 화면은 "꺼짐"으로 남고(되살리기 정보가 있는 것)
  보이는 탭부터 `claude --resume` 으로 되살아난다.
- 메모리에 있는 배치·이름·spaces·Codex 연결은 그대로 이어지고 저장 경로만 바뀐다(옮긴 파일과 같은 내용).
- 번들의 `ClaudeTermDaemon` 링크: Claude Code 는 세션을 시작할 때 hook 설정을 읽어 두므로, 이미 떠 있던 claude 는 갱신하기를 눌러도
  예전 경로(`…/ClaudeTermDaemon hook`)를 계속 부른다. 업데이트로 그 파일이 없어지면 그 세션들의 상태 기록이 끊기므로 링크로 새 데몬에 잇는다.
  예전 데몬이 다 끝난 뒤의 판에서 뺀다.

## Codex CLI

- 사이드바의 **+ codex**(좁은 사이드바에서는 **+ 새 세션 → Codex**)와 폴더·작업 트리의 오른쪽 클릭 메뉴에서 실행한다.
- 실행 중인 대화형 Codex만 화면의 셸 계보로 찾는다. `exec`·`app-server`·node 래퍼는 세션으로 세지 않는다.
- `CODEX_THREAD_ID`와 `AGENTDECK_PANE`(예전 데몬의 셸은 `CLAUDE_SESSIONS_PANE`), 훅 기록, 명시적인 `codex resume <UUID>` 인자로 세션을 연결한다. 폴더가 같다는 이유로 최근 대화를 연결하지 않는다.
  확인된 연결은 Codex PID·시작 시각과 함께 `term/codex-bindings.json`에 저장한다. 연결 전에도 프로그램명 **codex**는 표시된다.
- Codex의 `state_5.sqlite`·`thread_history_1.sqlite`와 기존 `sessions/**/*.jsonl`을 읽기 전용으로 읽어 이름·작업 상태를 표시한다.
  `CODEX_HOME`을 지정한 CLI는 해당 폴더를 읽는다. 이름 변경은 앱 내부 이름만 바꾼다. Codex 대화·설정·DB는 수정하지 않는다.
- 탭·분할 제목, 폴더·작업 트리 묶음, 작업 상태 점, 완료 확인·알림·Dock 배지에도 반영한다.
  Codex 하위 에이전트는 부모 세션과 연결해 표시하고, 작업 폴더가 작업 트리와 일치하면 그 아래에 둔다.
- **Codex 연결하기**는 `~/.codex/hooks.json`에 관찰용 훅을 추가한다(기존 설정 백업·다른 훅 보존).
  Codex의 **`/hooks`에서 새 훅을 검토·신뢰해야** 권한 요청·질문 대기·완료 상태를 정확하게 받을 수 있다.
  훅은 `AgentDeckDaemon codex-hook`으로 기록만 남기며, 승인 결정·모델 문맥은 반환하지 않는다.
  연결 전에 실행한 세션은 도구 실행 등에서 세션 ID가 확인된 뒤 이름·복원 정보가 연결될 수 있다.
- 데몬 재시작·재부팅으로 사라진 Codex 화면은 저장된 정확한 ID로 `codex resume <UUID>`를 실행한다.
  모델·프로필·권한 등의 원래 옵션과 `CODEX_HOME`을 이어받고, 첫 질문·`--last`·`--worktree`는 다시 실행하지 않는다.
  예전 Claude 전용 배치 파일도 그대로 읽는다.

## 터미널 찾기

- ⌘F·⌘G·⇧⌘G는 현재 화면 종류로 나눠 보낸다. Markdown 미리보기와 설정 창에서는 편집기의 숨은 텍스트 뷰로 보내지 않는다.
- 일반 버퍼는 scrollback+화면, Claude 등의 대체 버퍼는 현재 화면만 검색한다. 데몬의 지난 출력 전체 검색은 지원하지 않는다.
- TermLayout의 셀 추출·검색 인덱스·커서가 개수와 강조를 함께 정한다. 실제 셀 열을 기록하므로 출력한 공백·한글·줄바꿈에서도 같은 범위를 쓴다.
- 행 객체와 generation·열 수·다음 줄의 wrap/넓은 글자 여부로 추출 결과를 캐시하고, 바뀌지 않은 논리 줄은 검색 결과까지 재사용한다.
- 검색어 변경은 100ms 모으고 IME 조합 중에는 적용하지 않는다. 출력 직후 강조만 복원하고, 150ms 모은 갱신은 개수·기존 앵커 이후의 일치만 맞춘다. 출력 갱신으로 스크롤하지 않는다.
- 찾기 막대는 overlay라 PTY 행·열을 바꾸지 않는다. Esc는 수정 키 없이 검색 칸에 포커스가 있을 때만 닫는다.
- 찾기 막대 모양: 높이 32(× 배율), 아래쪽 줄 하나. 시스템 검색 칸(`NSSearchField` — 돋보기·지우기·포커스 링, 너비는 320 × 배율까지 — 길게 늘이지 않고 남는 폭은 빈 막대), 개수(일치가 없어도 보조 글자색 — 빨강은 "내 조작 필요"에만), "Aa"(눌러 두는 recessed 토글, "대소문자 구분"), ↑↓ 분할 버튼(한 번 누르면 한 번), 맨 오른쪽 ✕. 열릴 때 위에서 6pt 내려오며 나타나고 닫힐 때 걷힌다(`Motion.fast`). 키(↩·⇧↩·⌘G·Esc)는 그대로.

## 데몬 띄우기(launchd 작업)

**setsid 로는 데몬이 살아남지 못한다.** 예전에는 앱이 `posix_spawn` + `POSIX_SPAWN_SETSID` 로 데몬을 띄웠다. setsid 는 세션·프로세스 묶음만 바꾸고
앱의 **coalition** 은 그대로라, 데몬과 그 아래 셸·claude 가 모두 앱의 coalition 에 남는다. 앱(또는 화면 안에서 직접 실행한 AgentDeck 실행 파일)이 끝나면
loginwindow 가 그것을 "남은 앱"으로 보고(`applicationDeath … has related coalition pids [데몬, zsh, claude…]`) Background Task Management(BTM)에
뒤에서 돌아도 되는지 묻는다. BTM 이 허락하면 Dock 에 남은 아이콘으로 두지만, 모르는 앱 정체(새 묶음 ID·새 경로·작업 트리 빌드 등)로 결국
"not allowed to run in the background" 가 되면 `_LSForceQuitApplication … killing coalition pid <데몬>` — 데몬과 모든 화면이 **SIGKILL** 된다.
Dock 의 남은 AgentDeck 아이콘을 "강제 종료"해도 같다(2026-10-19 사용자 세션이 이렇게 두 번 끊김, unified log `category == "quitsupport"` 로 확인).
새로 설치한 동료도 똑같이 겪는다.

그래서 앱은 데몬을 자기 coalition 을 갖는 launchd 작업으로 띄운다(`TermWire/DaemonLaunchAgent`, 앱 `DaemonClient.launchDaemon`):

- 작업 이름 `dev.agentdeck.daemon.<term 폴더 경로의 FNV-1a 64 앞 12자리>`(데몬 하나 = term 폴더 하나라 그 경로로 정한다. 시험 폴더마다 다르다).
- `term/dev.agentdeck.daemon.plist` 를 쓰고 `/bin/launchctl bootstrap gui/<uid> <plist>`(셸 없이). 내용: `ProgramArguments` = [이 앱의 `AgentDeckDaemon`, `--root`, <데이터 위치>],
  `RunAtLoad`, `KeepAlive=false`(쉬다 끝나는 것과 싸우지 않게 — 그래서 `launchctl submit` 은 쓰지 않는다), `AbandonProcessGroup`(데몬이 끝나도 셸을 거두지 않게),
  `ProcessType=Interactive`, 표준 출력·오류 → `term/daemon-stderr.log`, `EnvironmentVariables`(아래).
- 데몬이 끝날 때(쉬다 끝남·SIGTERM) 자기 작업도 내린다(`launchctl bootout`, 끝날 때까지 최대 3초 기다림). 작업이 올라간 채 남으면
  LaunchServices 가 그 작업을 올린 앱에 묶어 둔다(`lsappinfo` 의 `loadedJobs`, loginwindow `has non-ignorable loaded jobs`) —
  그러면 앱이 끝난 뒤에도 Dock 에 남은 아이콘(exited-with-subordinates)으로 붙잡혀 BTM 판단을 받는다. 데몬과 함께 작업을 내리면
  예전처럼 데몬이 끝날 때 남은 아이콘도 사라진다(`applicationExited … has fully exited`). 이 묶임은 올린 쪽을 바꿔도
  (launchctl 의 책임 프로세스 떼기, 한 번짜리 올리기 작업, 실행 파일을 앱 밖으로 복사, 다른 이름 접두어) 없어지지 않았다(2026-10-19 실측).
- 강제로 끝난 데몬(SIGKILL)의 작업은 올라간 채 멈춰 있다. 다음에 띄울 때 `launchctl print` 로 **돌고 있지 않음을 확인한 뒤에만** `bootout` 하고
  새 plist 로 다시 `bootstrap` 한다(앱 경로·환경이 바뀌었을 수 있다). 돌고 있는 작업은 절대 내리지 않는다(내리면 launchd 가 SIGTERM → 화면이 다 끝난다).
  이미 올라가 있어 `bootstrap` 이 실패하면 `kickstart`(`-k` 없이 — 돌고 있으면 그대로)로 시작만 한다.
- 앱은 소켓에 붙지 못할 때만 띄운다. 이미 돌고 있는 데몬(예전 방식으로 뜬 것 포함)에는 그대로 붙고, 띄우는 방식을 바꾸려고 다시 띄우지 않는다.
  예전 방식으로 뜬 데몬은 스스로 끝난 뒤(화면을 다 닫고 60초, 재부팅 등) 다음에 띄울 때부터 launchd 작업이 된다.
- 붙기·띄우기·기다리기는 메인 스레드 밖에서 한다(`TermWire/DaemonConnector` 순서, 앱 `DaemonClient.connect`). 그동안 터미널 자리와 상태 줄에
  "세션 데몬 연결 중…", 붙으면 목록을 받아 화면을 붙인다. launchctl 은 한 번에 최대 3초(넘으면 띄운 그 launchctl 만 SIGKILL 하고 실패로 본다).
  다 실패하면 상태 줄에 빨간 줄과 1·2·4·8·16·30초(최대) 간격으로 다시 시도(2초 새로 고침은 그 전엔 건너뛴다, 새 화면을 열면 바로 다시).
  예전 방식(posix_spawn)으로 띄웠거나 이미 돌던 데몬이 이 폴더의 launchd 작업이 아니면 상태 줄에
  "세션 유지 제한 — 앱을 강제 종료하면 세션이 끝날 수 있습니다"(launchctl 이 답하지 않아 모르면 표시하지 않는다).
- 올렸는데 3초 안에 소켓이 안 생기면(막 끝나던 데몬의 작업이 아직 내려가는 중이었던 경우 등) launchd 로 한 번 더 띄우고, 그래도 안 되거나
  launchctl 이 실패하면 예전 방식(posix_spawn + setsid)으로 띄우고 `term/daemon.log` 에 남긴다(앱은 계속 쓸 수 있다 — 단 coalition 위험은 그대로).
  시험용 `AGENTDECK_DAEMON_DIRECT=1` 이면 처음부터 예전 방식.
- **환경**: launchd 작업은 앱의 환경을 이어받지 않는다. 예전처럼 화면 셸이 앱 환경을 그대로 받게, 띄울 때 앱 환경을 `EnvironmentVariables` 로 넘긴다
  (PATH·LANG/LC_*·SHELL·HOME·USER·LOGNAME·TMPDIR·SSH_AUTH_SOCK·`AGENTDECK_*` 시험 변수 등 전부). 빼는 것: launchd 가 작업마다 정하는 `XPC_SERVICE_NAME`·`XPC_FLAGS`,
  앱 표시 `__CFBundleIdentifier`, 셸이 정하는 `_`·`PWD`·`OLDPWD`, 앱을 띄운 화면·세션 표시(`AGENTDECK_PANE`·`CLAUDE_SESSIONS_PANE`·`CODEX_THREAD_ID`·`CLAUDECODE`·`CLAUDE_CODE_*` 등).
  화면마다 데몬이 넣는 값(TERM·COLORTERM·TERM_PROGRAM·AGENTDECK_PANE·LANG 채우기)은 예전과 같다. 올린 뒤에는 plist 에서 환경을 지운다
  (launchd 는 올릴 때 읽은 내용을 쓴다 — 토큰 같은 값이 파일에 남지 않게). 남는 plist 는 이름·경로 기록이고 삭제 스크립트가 `Label` 을 읽는다.
- 데몬은 시작할 때 어떻게 떴는지 남긴다(`시작 (launchd 작업 dev.agentdeck.daemon.…)` 또는 `시작 (직접 띄움(posix_spawn), 부모 pid N)`).
  SIGTERM 을 받으면 `SIGTERM 받음, 끝냄 (화면 N개, 연결 M개)` 를 남기고 끝난다 — 기록 없이 사라졌으면 SIGKILL(강제 종료) 이다.
  launchd 작업이면 이어서 `launchd 작업을 내림: <이름>`.
- 재부팅·로그아웃하면 작업은 사라진다(`~/Library/LaunchAgents` 에 두지 않으므로 로그인할 때 저절로 뜨지 않는다 — 예전과 같다).
- 삭제(`install.sh --uninstall`): 데몬을 끄기로 확인받은 뒤(끈 데몬은 스스로 작업을 내린다), 데이터 폴더의 `term/dev.agentdeck.daemon.plist` 에
  적힌 작업이 남아 있으면 `launchctl bootout` 하고 plist 를 지운다. 아직 돌고 있는데 끄기로 한 데몬이 아니면(개발 빌드 등) 그대로 둔다.
- 남은 위험: 앱이 끝난 뒤 데몬이 도는 동안은 여전히 Dock 에 남은 아이콘(올린 작업 때문)이 있고, BTM 이 "허락 안 됨" 이라 하거나 그 아이콘을
  강제 종료하면 loginwindow 가 `_LSForceQuitApplication` 을 부른다. 그때 죽이는 대상은 앱의 coalition·하위 앱이고 데몬은 거기에 없지만,
  올라간 작업을 어떻게 다루는지는 실측하지 못했다(허락 안 됨 경로를 재현하지 못했고, Dock 강제 종료는 사람이 눌러야 한다).
- 확인: `launchctl print gui/$UID/<이름>`(state·pid), 데몬 `ps -o ppid` 가 1. 이름은 `term/dev.agentdeck.daemon.plist` 의 `Label`.

## 브라우저(세션별 창 · 세션 창 안)

에이전트가 `abx`(agent-browser 저장소 `packages/abx`)로 쓰는 브라우저를 세션마다 별도 창으로, 또는 세션 창 안 browser 도구로 본다(0.9). 설계·검증: agent-browser 저장소의
`research/agent-deck-browser-pane.md`·`research/M0-agentdeck-report.md`. (1·2단계에서는 분할 화면 잎이었다 — 터미널과 자리를 다투고
페이지 크기가 칸에 묶여 0.6 에서 창으로 바꿨다. 예전 배치의 `browser:<UUID>` 잎은 읽을 때 뺀다.)

- **화면 하나 = 기본 브라우저 하나 + 추가 브라우저.** 데몬이 모든 화면 셸에 `ABX_*` 환경 변수를 넣는다(`TermWire/BrowserBinding`): 세션 이름 `ad-<화면 ID 앞 12자리>`,
  소켓 `term/abx/`(경로가 길어 유닉스 소켓 한도 104바이트를 넘으면 `<TMPDIR>/agentdeck-abx-<term 경로 해시>`), 상태 `term/abx/state/`,
  프로필 `term/abx-profiles/<세션>`, 로그인 템플릿 `term/abx-profiles/template`(있으면 새 프로필을 복사해 시작),
  창 없이(`ABX_HEADLESS=1`), 사람 입력 잠금(`ABX_LOCK_INPUT=1`), 페이지 위 잠금 배너 끔(`ABX_LOCK_BANNER=0`), 받아 둔 브라우저 폴더
  `ABX_BROWSERS_DIR`(`~/.abx/browsers`, 시험용 `AGENTDECK_BROWSERS_DIR`). 브라우저 실행 파일은 abx 가 세션을 처음 띄울 때 고른다:
  `AGENTDECK_BROWSER`(→ `ABX_BROWSER`, 고정) → 이미 쓴 세션은 그 브라우저(프로필을 만든 브라우저를 바꾸지 않음, 지워졌으면 다음) →
  `ABX_BROWSERS_DIR` 에서 확인 표식(`abx-browser.json`)이 있는 가장 높은 판 → 엔진이 찾는 설치된 Chrome.
  화면 ID 로만 정해지므로 되살린 화면은 같은 브라우저·같은 프로필(로그인 유지)을 쓴다. 브라우저는 그 셸의 claude·codex 가 `abx` 를 처음 쓸 때 뜬다.
  로그인을 나눈 추가 브라우저(`b2`…)는 `<세션>.browsers.json` 으로 안다(`AbxStateReader.browsers`). 상태 파일은 추가 브라우저의 세션 이름
  (`x<n>-<해시>`)으로 읽고, 명령은 기본 브라우저의 환경에 `ABX_USE_BROWSER=<id>` 를 더해 부른다(`AbxSession.environment` 한 곳 — 추가 브라우저의 이름을
  `ABX_SESSION` 으로 주면 abx 가 거절한다). 화면을 닫으면 추가 브라우저도 끄고(프로필은 남김), 쉬게 하기·준비 확인도 브라우저마다 한다.
- **화면 배율·선명도:** 창 없는 Chrome 은 기본으로 800×600·1배 화면에 그려 레티나 칸에서 흐리고 사이트는 작은 화면으로 안다. 그래서
  `ABX_BROWSER_ARGS="--screen-info={<픽셀 폭>x<픽셀 높이> devicePixelRatio=<배율>}"`(주 화면, `BrowserBinding.mainDisplay`)로
  일반 Chrome 처럼 실제 화면 크기·배율로 그리게 한다(abx 가 launch.json 에 남기고 띄울 때 엔진 `AGENT_BROWSER_ARGS` 로 넘김, 다음 실행부터 적용).
  페이지 크기는 지금처럼 칸(점)에 맞추고(`Browser.setWindowBounds`), 받는 그림 크기는 설정 → 브라우저 → 선명도(`term/browser-view.json`,
  `BrowserViewOptions`): 표준 1440×900·품질 75 / 선명(기본) 2560×1600·85 / 최고 3840×2400·85. 해상도: 칸에 맞춤(기본, 같은 크기의
  Chrome 창과 같음) 또는 1280×800·1440×900·1920×1080 고정(그 크기로 그리고 칸에 비율 유지로 줄여 보임). "데스크톱 화면 유지"를 켜면
  (칸에 맞춤일 때) 칸이 폭 1024 보다 좁아도 칸 비율 그대로 폭 1024 로 그리고 줄여 보인다. 모두 열린 화면에 바로 적용(선명도는 screencast 를 다시 붙임).
  abx 는 새로 띄우는 브라우저에 `--disable-features=Translate,OmniboxEverywhere` 를 붙인다(Chrome 156 의 "데스크톱에서 검색"이
브라우저마다 메뉴바에 돋보기를 띄우고 백그라운드로 남아서; Chrome 은 마지막 `--disable-features` 만 읽어 한 플래그로 합친다).
사용자 에이전트(HeadlessChrome)·`navigator.webdriver` 는 그대로 둔다(에이전트 브라우저임을 숨기지 않음).
- **`abx` 명령(앱에 든 abx):** 앱 묶음에 abx 단일 실행 파일과 엔진(`Contents/Helpers/abx`·`agent-browser`, bun --compile)과
  에이전트 안내(`Contents/Resources/abx/SKILL.md`, 넣은 판은 `VERSION`)가 든다(`scripts/build-term-proto.sh` 가 agent-browser 저장소에서 만들어 넣음).
  데몬은 뜰 때 `term/bin/abx`(그 abx 를 실행하는 작은 스크립트 — 엔진 실행 파일은 PATH 에 보이지 않게, `AGENTDECK_ABX` 로 바꾼 abx 도 이름이 abx)를
  맞추고 화면 셸 PATH 맨 앞에 둔다. 로그인 셸 설정이 PATH 순서를 바꾸므로 사용자가 따로 설치한 abx(`~/.local/bin` 등)가 있으면 그것이 이긴다(개발용).
  앱이 abx 를 찾는 순서(`AbxRunner.locate`): `AGENTDECK_ABX` → 앱 묶음 → PATH.
- **예전 데몬:** 앱을 바꿔도 떠 있던 데몬은 그대로라(세션 유지) 예전 데몬이 띄운 셸에는 위 값이 없다. 데몬은 `DaemonState.features` 에
  `browser` 를 알리고, 없으면 앱이 사이드바에 "세션 데몬이 예전 버전"을 알린다(모든 세션을 닫고 다시 켜거나 재부팅하면 새 데몬).
- **상태(모든 화면, 스트림 없이):** `BrowserStatusStore`(TermModel 이 가짐)가 abx 상태 파일을 직접 읽는다(`BrowserCore/AbxStateReader` —
  abx `status --json` 과 같은 규칙: 엔진 소켓이 연결을 받아야 실행 중, 잠금 소켓 + 살아 있는 잠금 pid 면 AI 제어, handoff 파일이면 사용자,
  writer 가 살아 있으면 넘기는 중, 탭은 `tabs.json`). abx 폴더(소켓·상태, 모든 세션이 같이 씀) 변경 즉시 + 2초마다. 세션마다 프로세스를 띄우지 않는다.
  화면마다 모든 브라우저의 상태와 작업별 done 을 함께 읽고(`[BrowserOverview.Browser]`), 🌐·목록·알림은 합친 것(조작 필요가 먼저).
  `BrowserIndicator`: 브라우저 · 에이전트 제어 중 · 내가 조작 중(앱의 "제어 가져오기" — handoff 글이 `AbxHandoff.takeMessage`) ·
  나를 기다림(에이전트가 넘김) · 넘겨받는 중.
- **보이는 곳:** 세션 창 오른쪽 아래 🌐 버튼(`BrowserToggleButton`) — 읽을 만한 상태(에이전트 제어 중·내가 조작 중·내 조작 필요 !·넘겨받는 중)면
  오른쪽 아래 자리를 지킨 채 왼쪽으로 늘어나 🌐 + 상태 글자 알약(에이전트 제어 중만 `agent` 초록 테두리·글자, 내 조작 필요는 빨강 점, 결과 있음은 `statusDone`, 그 밖은 중립), 쉬는 중·없음은 28pt 버튼. 화면 제목 줄 칩은 없앴다
  (0.9.x 까지 `SplitContainerView.setChips`; `BrowserChipView` 는 브라우저 창 머리 줄의 상태 알약으로만 쓴다). spaces 목록 세션 줄에도 🌐(상태 색, 기다림은 !).
  🌐 버튼·목록 아이콘·⇧⌘B(셸 메뉴 "브라우저 열기") = 그 세션의 브라우저.
- **나를 기다림:** Dock 배지(터미널 대기와 합쳐 화면당 한 번), macOS 알림("내 조작 필요 · <작업> (<추가 브라우저>) · <세션>" + 에이전트 글 — 누르면 그 작업을 크게, 그 창을 보고
  있으면 알리지 않음, 앱을 켠 첫 상태는 기억만, 같은 글은 한 번). 내가 가져온 것은 알리지 않는다.
- **표시 방식(0.9, `BrowserCore/BrowserDisplay`, 별도 창 머리 줄 "⋯" 메뉴 · 작은 창 제목 줄 "별도 창으로 떼기"):** 보는 곳(별도 창 / 세션 창 안) + 창 동작(일반 창[기본] /
  AgentDeck 쓸 때만 위 — 앱이 앞일 때만 `.floating`, `didBecomeActive`·`didResignActive` 로 다시 적용 / 항상 위 `.floating`).
  고르면 그 세션 값이 되고 새 세션의 기본값도 된다 — 기본값이 바뀌기 전에 열려 있는 다른 세션의 지금 값을 먼저 그 세션 값으로 적어 두어
  다른 세션이 따라 움직이지 않는다. `term/browser-display.json`(`defaults` + `sessions[세션 이름]`). 메뉴는 "세션 안으로 보기" + "다른 창 위에"(창 층)
  세 가지뿐이다(세션 창 안에서는 "표시" 버튼 없이 작은 창 제목 줄 아이콘 버튼이 같은 일을 한다) — 옆 도크 항목은 없다.
- **칸은 세션마다 하나(`BrowserWindows` 가 가짐):** `BrowserPaneView`(스트림·고른 탭·맞춘 크기)는 창이나 도크가 빌려 단다 — 한 세션의
  브라우저는 한 곳에만 보인다. 안 보이면(숨김·가려짐·다른 세션으로 감·최소화) `BrowserFeed.pause()`(watch 파일 빼고 연결을 끊되
  고른 탭·사람이 연 탭·맞춘 크기는 둔다), 다시 보이면 `resume()`(실행 중인 브라우저를 다시 찾음, 그사이 닫힌 탭은 잊음).
  끝내기(`dispose`)는 세션이 닫힐 때만.
- **세션 창 안(`BrowserDockController`, ToolWindows 의 `browser` 도구 — 처음엔 숨김, 오른쪽, 기본 폭이면 창 폭의 45%(최소 640pt, 터미널 쪽 560pt 남김)로 넓힘. 도크는 2400pt 까지 넓힐 수 있다 — 넓은 도크는 페이지가 1:1):** 세션 창에서
  고른 에이전트 세션(편집기·로컬 화면은 빼고)을 따라간다. 그 세션이 별도 창으로 보는 세션이면 안내("별도 창에서 보는 중" ·
  "여기서 보기" · "창 앞으로/창 열기"). 페이지 크기: 해상도가 칸에 맞춤이면 도크 폭이 1024 이상일 때 칸 그대로(1:1 — 창과 같은 글자 크기),
  좁으면 폭 1024 에 높이 = 1024 × 칸 높이/폭(최대 4096) 으로 그리고 줄여 보인다(`BrowserViewOptions.pageSize(for:docked:)`) —
  빈 띠 없이 칸을 채우고, 좁은 도크에서도 데스크톱 배치. (0.9.1 까지는 폭 1280 고정이라 좁은 도크에서 반 크기로 작게 보였다.) 창↔도크로 옮기면 AI 차례여도 한 번 맞춘다(writer 자리).
  도크 브라우저에 키보드가 있으면 ⌘W 는 도구만 숨기고, 뒤 터미널·편집기에 하는 단축키·메뉴(지우기·찾기·나누기·저장·이동…)는
  브라우저로 보낸다(`paneOnlyActions`) — 탭·도구·세션 전환은 그대로.
- **작은 창(세션 창 안에 떠 있는 패널, `FloatPanel` — 작은 터미널과 같이 씀)과 🌐 버튼(`BrowserToggleButton`):** 세션 창 구석(기본 **오른쪽 위** = 탭 줄 오른쪽 끝, 세로 가운데·오른쪽 8pt — 찾기 막대·편집기 첫 줄·오른쪽 분할 화면 모서리를 덮지 않는다. **탭 줄은 알약 묶음 폭(🌐 가 상태 글자로 늘면 그만큼 더)만큼 오른쪽을 비운다** — `TabBarFit.reserve`, 탭과 "+" 는 그 안쪽에만 놓이고 모자라면 긴 제목부터 줄이고(`TabBarFit.titleWidths`, 최소 24pt) 그래도 안 들어가면 ⌄ 메뉴로 보내(아래 "탭 줄 넘침") 알약 아래로 들어가지 않는다. 화면(탭)이 없어도 알약은 그대로 있다(탭 줄이 제목 줄로 늘 있어 그 안 오른쪽 끝 — 빈 화면에서도 🌐 로 브라우저를 열 수 있다). 작은 창은 탭 줄 아래 14pt(알약이 맨 위에 있으면 알약 줄 아래); 설정 → 화면 "작은 창 버튼 위치"에서 오른쪽 아래로 — 이때는 아래·오른쪽 22pt 로 터미널 스크롤바를 피함) 🌐 버튼(28pt 둥근 모서리 버튼 — 15pt 가는 기호, 올리면·켜지면 `chromeRaised` 바탕(Motion.fast), 커서는 화살표 — + 상태 알약, 왼쪽으로 늘어남)이
  browser 도구를 켜고 끈다(⌘⇧B 와 같음, 세션이 별도 창이면 세션 창 안으로 옮기며 연다; 열려 있으면 버튼이 채워져 보인다). 세션 창 안 브라우저는
  **작은 창만** 있다(옆 도크는 UI 에서 뺐다 — "옆에 붙이기"·왼쪽에/오른쪽에·보기 메뉴 위치 항목 없음; 시험 명령 `dock browser left|right` 만 남음).
  예전 `ui.json` 에서 브라우저가 옆 도크에 붙어 있었으면 읽을 때 작은 창으로 옮긴다(보이고 있었으면 작은 창을 띄움, `ToolLayout.init(from:)`).
  작은 창은 `host.view` 안, 터미널 위에 뜨며 기본은 **버튼 줄 바로 아래의 오른쪽 위**(여백 14pt), 호스트의 45%×65%(최소 360×260, 항상 호스트 안). 구석은 `ToolLayout.floatCorner`(`FloatCorner` topRight[기본]·bottomRight, `ui.json` 의 `floatCorner`, 빠진·모르는 값은 topRight)이고 `FloatSpec.defaultRect/largeRect(in:corner:edgeInset:)` 가 순수 함수로 자리를 낸다(오른쪽 아래는 예전 그대로). 설정을 바꾸면 바로 버튼을 다시 붙이고 두 작은 창의 저장된 자리(`frame`)를 지워 새 구석의 처음 자리로 다시 연다(세션마다 열림은 그대로). 시험: `float-corner <top|bottom>`.
  제목 줄을 끌어 옮기고 가장자리·모서리를 끌어 크기를 바꾸며 아이콘 버튼(별도 창으로 떼기·크게/작게·✕, 24pt, 글자 배율을 따름)이 있다.
  커서: 안쪽 터미널·브라우저 화면이 자기 영역 전체에 커서를 선언해 겹친 패널이 지면 I빔이 보였으므로, 제목 줄은 화살표·가장자리는 맨 위
  덮개(`FloatEdgeCursorView`)가 크기 바꾸기 커서를 선언하고 `cursorUpdate` 추적 영역을 보조로 둔다. 브라우저 화면은 마우스 밑 요소의 커서를
  페이지에 물어(`PageCursor`, 80ms 에 한 번·앞선 물음이 끝나야 다음) 손가락·I빔 등으로 보이고 못 읽으면 화살표.
  자리는 호스트 대비 비율(`FloatFrame`, 창 종류마다 하나)로 `ui.json` 의 `browserFloat`·`terminalFloat`(`frame`)에 저장해 창 크기가 바뀌어도 안에 남는다.
  **열림·닫힘은 세션마다**(`FloatState.openSessions` = 세션 키 `BrowserBinding.sessionName`, `ui.json` 의 `sessions` 배열): 세션 창에서 고른 세션이
  바뀌면(`BrowserWindows.follow` → `BrowserDockController.follow` → `onOwnerWillRefresh`) 두 작은 창이 각각 그 세션이 열어 둔 것만 보이고,
  🌐·⌨·⌘⇧B·⌃`·✕ 는 고른 세션 몫만 바꾼다. 새 세션은 둘 다 닫힌 채. 없어진 세션의 기록은 목록이 바뀔 때 지운다(`ToolLayout.prune` — 살아 있는 세션을 하나도 모르면 지우지 않는다). 열림 기록을 지우는 것은 사람이 닫을 때(`setShown(false)`, 숨기기)뿐이고, 도크로 옮기기·배치 정리(`normalize`)는 화면에서만 내린다(`FloatState.hide`). 시험 출력(`browsers`·`scratch-state`)에 `session=`(지금 따라가는 세션 키)·`open-sessions=` 가 나온다.
  예전 파일의 전역 `shown` 은 읽지 않는다(세션마다 처음엔 닫힘). `FloatState.shown` 은 고른 세션 몫을 비춘 값이라 저장하지 않는다. 모델은 도구 쪽을 건드리지 않고 작은 창이 떠 있는 동안
  `sides[.browser] = .hidden`(도크와 작은 창은 한 곳만)이라 도크 배치 논리가 그대로다.
  안의 내용은 `BrowserDockController` 가 보여 주는 같은 칸(옮겨 달기, 도구가 보일 때만 스트림, `docked` 크기). ⌘W 는 작은 창만 닫는다.
  시험: `dock browser float`, `uilayout`·`browsers`(`browser-float` 줄: 방식·저장된 자리·창 좌표 자리, 알약이 탭 줄 안이면 `tab-row tabs+plus-maxX … pills-minX … overlap=no|YES`).
- **작은 창 투명도(`FloatPanel`, 브라우저 작은 창·작은 터미널 둘 다):** 제목 줄의 "⋯" 버튼(또는 제목 줄 오른쪽 클릭) → "투명도" ▸ 100·90·80·70%(고른 것에 체크, 기본 100% = 예전 모습).
  종류마다 따로 `UserDefaults` 에 정수 퍼센트로 둔다: `floatPanel.opacity.browser`·`floatPanel.opacity.terminal`(없거나 다른 값이면 100). 다시 켜도 유지.
  포인터가 창 위에 있거나, 키보드 포커스가 창 안(브라우저 화면·터미널·찾기 막대)에 있거나, 창을 끄는 중이면 100%, 포인터가 나가고 포커스도 없으면 고른 값으로 돌아온다
  (`Motion.standard` 0.2초 ease-out, 동작 줄이기·창이 처음 놓일 때는 바로). 손쉬운 사용의 "투명도 줄이기"(`accessibilityDisplayShouldReduceTransparency`)가 켜져 있으면 고른 값과 상관없이 늘 100%(저장된 값은 그대로, 설정이 바뀌면 `accessibilityDisplayOptionsDidChangeNotification` 으로 바로 반영). 제목 줄·테두리·그림자는 늘 또렷하고 안쪽만 옅어진다:
  브라우저는 안쪽 내용 전체(페이지 그림 포함)의 opacity 와 바탕 알파, 작은 터미널은 바탕만 — 터미널 뷰의 기본 바탕(`backgroundOpacity` 0)을 투명하게 두고 창 바탕 레이어의 알파가 투명도라 글자·커서는 그대로 불투명하다
  (100% 일 때는 터미널이 바탕을 직접 칠해 예전과 같다; 모양이 바뀌면 터미널이 바탕을 불투명으로 다시 칠하므로 한 번 더 건다).
  창의 `alphaValue`(자동 열기·닫기의 나타남이 쓴다)는 건드리지 않는다. 별도 브라우저 창(`BrowserWindowController`)에는 적용하지 않는다(작은 창만).
  시험: `panel-opacity <browser|scratch> [100|90|80|70] [blur] [/절대경로.png]`(저장하지 않고 상태 한 줄 출력, blur = 포커스를 창 밖으로, 경로 = 줄무늬 바탕 위에 층째 그린 그림), `layer-snap <경로>`(주 창을 층째).
- **작은 터미널(⌃`, `ScratchTerminals`·`ScratchToggleButton`):** 🌐 왼쪽(8pt)의 터미널 버튼(28pt, `terminal` 기호; 열리면 `terminal.fill` + 밝은 바탕, 닫아 둔 채 명령이 돌면 숨 쉬는 `statusWorking` 점. 두 버튼의 공통 바탕은 `FloatPillButton`)이
  고른 세션의 임시 셸 창을 켜고 끈다. 창은 `FloatPanel`(호스트의 50%×40%, 최소 360×200)이고 **기본 자리는 이 세션의 브라우저가 보이는지에 따라 다르다**(`ToolLayout.terminalRect`·`terminalRectKind`, 순수 함수 `FloatSpec.defaultRect(in:corner:edgeInset:besideBrowser:)`): 브라우저가 안 보이면 터미널 혼자 구석에 붙는다(오른쪽 위면 버튼 줄 아래, 오른쪽 아래면 🌐 버튼 위 — 브라우저와 같은 쪽·같은 edgeInset); 함께 보이면 나란히(오른쪽 위는 브라우저 처음 자리의 왼쪽 같은 높이에서 겹치지 않게 — 모자라면 폭을 줄이되 최소 폭까지, 오른쪽 아래는 왼쪽 아래 14pt). 브라우저가 열리고 닫힐 때(세션 전환 포함) 터미널이 아직 기본 자리면 다시 놓는다(크기가 같으면 0.18초 미끄러짐 — 줄바꿈이 일어나지 않게 자리만 바뀔 때만). 끌거나 크기를 바꿔 저장된 자리(`terminalFloat.frame`)는 자동으로 옮기지 않는다. "크게" 는 그대로. `scratch-state` 의 `rect=default-alone|default-beside|saved` 로 확인. 창은 제목은 "⌨ 터미널 · 세션 이름 · 폴더",
  버튼은 끝내기(셸 종료, 다음엔 새 셸 — 되돌릴 수 없어 "크게"와 8pt 떨어지고 올리면 빨강)·크게/작게·✕(숨김, 셸은 계속). 제목은 "터미널"(시스템 semibold) + 이름·폴더(고정폭, `textSecondary`). 창은 나타날 때 투명 → 불투명 + 아래에서 6pt 떠오르고 닫힐 때 같은 모습이 내려앉으며 사라진다(`Motion.standard`, 동작 줄이기·앱이 막 뜬 3초 안에는 없음). **세션마다 임시 셸 하나**, 처음 열 때 만들고 작업 폴더 = 그 세션의 지금 폴더
  (`PaneRow.cwd`, 없으면 홈). **세션이 아니다:** 데몬에는 보통 화면(PTY)이지만 ID 가 `scratch-<세션 화면 ID>`(`TermLayout/ScratchPane`)라
  `TermModel.apply` 가 데몬 목록을 읽자마자 떼어 낸다 → 목록·탭·Dock 배지·알림·hook/상태 추적·되살리기(`Workspace.reconcile` 의 새 탭 채택 포함)에는
  보통 화면만 들어간다. 데몬·와이어는 그대로(예전 데몬도 됨). 주인이 없는 임시 셸(세션이 닫힘)은 `updateScratch` 가 끝낸다.
  앱을 다시 켜도 데몬이 살아 있으면 ID 로 주인을 찾아 이어 쓰고, 데몬이 바뀌었으면 셸도 사라진다(세션으로 되살리지 않는다).
  뷰(`PaneTerminal`)는 창이 보이는 동안만 만들고 닫으면 버린다(다시 열면 데몬의 지난 출력으로 되살림). 키보드는 열 때 그 터미널로, ⌘W 는 이 창만 숨기고,
  지우기·찾기 단축키는 이 터미널에 한다. 시험: `scratch show|hide|toggle|end`, `scratch-state`(`uilayout` 에도 나옴).
- **끄는 동안 페이지 크기 유지(`BrowserPaneView.beginResizeGesture`·`setLiveResizing`):** 작은 창을 끌어 옮기거나 크기를 바꾸는 동안, 그리고 창 크기를
  끄는 동안(`viewWillStartLiveResize`)에는 페이지를 다시 맞추지(`feed.fit` → `Browser.setWindowBounds`) 않고 그림만 칸에 맞춰 줄이고 늘린다(`placeImage` 가
  비율을 지켜 빈 띠). 끝나면 크기가 바뀌었을 때만 한 번 맞춘다. 옮기기만(크기 그대로)은 맞추지 않는다. 그 밖의 크기 변화는 그대로 0.3초 모았다 한 번.
  AI 가 입력을 쥔 동안 크기를 바꾸지 않는 규칙(`applySize`)은 그대로다.
- **끄는 동안 자동 배치 보류(`TermLayout/FloatLayoutGate`, `ToolWindowsController.floatGate`):** 작은 창(브라우저·작은 터미널 각각)을 끌기 시작(`onGestureBegan`)부터
  끝(`onGestureEnded`)까지, 그 창의 자동 배치(`layoutFloat` — 세션 목록 갱신 `rowsChanged`→`applyScratch`, 호스트·탭 줄 크기 변화, 글꼴 배율,
  브라우저가 열고 닫혀 바뀌는 작은 터미널 기본 자리 혼자↔나란히)는 미뤄 두었다가 끝나면 한 번만 돌린다. 안 그러면 데몬의 일상 갱신(`bufferedBytes`)이
  끄는 도중 저장된·기본 자리로 되돌려 창이 튀고 마우스를 뗄 때 엉뚱한 자리가 저장된다(`FloatPanel` 은 뗄 때만 저장). 끌기 끝의 저장·"크게/작게"는
  `userInitiated` 라 막지 않는다. 자리가 안 바뀐 클릭은 저장하지 않고(기본 자리가 저장된 자리로 굳지 않게), 끄는 중 창이 호스트에서 빠지면 끝을 알린다.
- **자동 열기와 끝나면 끄기(`BrowserCore/BrowserAutoOpen` 의 순수 규칙 `BrowserAutoState`·`BrowserAutoPolicy`,
  화면 쪽 `BrowserAutoController`(TermModel.browserAuto) + `ToolWindowsController.autoSetBrowser`):** 상태는 세션마다 메모리에만 두고, 모든 브라우저·작업을 합쳐 본다.
  설정 → 브라우저 "에이전트가 브라우저를 쓰면 작은 창 자동 열기"(기본 켬, `ui.json` 의 `autoOpenBrowser`, 모르는 값은 켬).
  - **시작 신호:** 어느 브라우저든 제어가 `agent`(잠금 소켓 + 살아 있는 잠금 pid). `BrowserStatusStore` 가 abx 폴더 쓰기 이벤트를 0.15초 모아 읽거나 2초마다 읽는다. 앱을 켠 첫 상태는 기억만.
    작은 창이 닫혀 있고, 설정이 켜 있고, 그 세션이 브라우저를 세션 창 안에서 보고, 이번 작업 중 사람이 닫은 적 없을 때만 연다. 키보드 포커스는 옮기지 않는다.
    잠금은 30초 쉬면 풀리므로 끝으로 보지 않는다: 모두 done 이거나 브라우저가 꺼졌거나 정리한 뒤(누르거나 고정해 두는 화면은 턴이 끝나고 60초 뒤)(`runOver`·`runOpen`)에 일해야 새 작업이고, 그때 누른 기록·닫은 기록을 지운다.
  - **끝 신호 `<세션>.done.<작업 key>.json`(`AbxDone`):** 작업 시작(앱이 본 때 − 3초)보다 오래됐거나 이미 처리한 것은 버린다. `requested`(남긴 결과)가 있으면 창을 둔 채(닫혀 있고 자동 열기가 켜 있으면 열고)
    그 탭을 보이고(`BrowserPaneView.showResult` — 앱이 고정한 것이라 다음 작업이 시작되면 푼다) 🌐 알약에 "결과 있음"(약 60초).
    사람이 고른 작업·탭·모두 보기나 쥔 탭이 있거나, 저절로 뜬 모두 보기에서 다른 작업이 아직 일하면(모두 멈춘 뒤 보인다) 화면은 그대로 두고 알약과 "모두 보기" 단추로만 알린다(`BrowserPick` — 앱이 고른 것과 사람이 고른 것을 구별).
  - **끝나면 끄기(`BrowserAutoState.ending`, 작업 하나에 한 번):** ① 모든 브라우저의 모든 작업이 done → 5초 뒤 화면을 닫고, 켜진 브라우저가 있으면 `abx rest --if-unused-for 5`.
    5초 안에 새 작업이 시작되면 거둔다. done 없는 작업(main 도)이 있으면 쉰 지 오래여도 ①이 아니다. ② done 없이 턴이 끝남(세션이 완료·쉬는 중 — 입력 대기·오케스트레이션·백그라운드 일은 아님)이 60초 이어지고 그동안 어느 브라우저도 쓰지 않고 에이전트가 입력을 쥐지도 않음 →
    모두 `abx rest --if-unused-for 60` 뒤 화면을 닫는다. 작은 창·도크·별도 창 모두, 누가 열었는지는 묻지 않는다. 늘 `rest` 다(`down` 아님 — 로그인·탭 기록이 남는다).
  - **그대로 두는 때:** 확인이 필요한 것이 남음(`needsUser`: 결과로 남긴 탭·넘긴 탭·전체 넘김·답 안 한 대화상자·사용자의 탭), 이번 작업 중 화면을 눌렀거나 제어를 가져옴(`userInteracted`), 사람이 칩으로 탭을 고정함.
    대화상자는 화면을 받는 동안만 안다(`BrowserPaneView.dialogs`).
  - **저절로 닫은 것은 사람이 닫은 것이 아니다**(`autoClosed`): 자동 열기 설정이 켜 있으면 다음 작업 때 보던 자리(별도 창이면 그 창)에 다시 연다.
    저절로 여는 것은 앱을 앞으로 가져오거나 키 창을 뺏지 않고, 다른 앱을 쓰는 중이면 별도 창을 맨 뒤에 둔다("항상 위"도 — AgentDeck 으로 돌아오면 올린다. `BrowserQuietOpen`). 사람이 닫으면 `dismissedThisRun` — 그 작업이 끝날 때까지 다시 열지 않는다.
    끝난 뒤 사람이 열면 "작업이 끝나서 껐습니다" + "다시 켜기"(`endedOff`)이고 다시 닫지 않는다.
  - **세션마다:** 백그라운드 세션의 열기·닫기는 그 세션의 열림 기록(`FloatState.setOpen`)과 알림만 바꾸고, 그 세션으로 갔을 때 보인다. 보이는 세션만 애니메이션.
  - 시험: `browser-autostate`(세션마다 `autoOpened`·`dismissed`·`badge`·`interacted`·`runOpen`·`endedAt`·`closeAt`·`autoClosed`·`pinned`·`resting`), `browsers` 의 `browser-state` 줄 `badge=`.
- **모두 보기와 크게 보기(`BrowserCore/BrowserOverview` 의 순수 규칙, 화면은 `BrowserOverviewView`·`BrowserPaneView`):** 보일 작업(일하는 중·내 조작 필요·내가 조작 중·방금 끝남)이 둘 이상이면 격자,
  하나면 그 작업을 크게. 칸 = 작업 이름·브라우저 이름·상태 알약·페이지 제목·그림(그림이 없으면 까닭 글). 칸을 누르면(Tab·Space·VoiceOver 도) 크게, 머리 줄 "모두 보기" 단추(개수·상태)로 돌아온다.
  고른 것(`Layout.choice`)은 다음 계산에 되넣는다 — 사람이 쥔 화면은 새 작업이 와도 저절로 바뀌지 않고, 고른 작업의 탭이 닫히면 마지막 그림과 "끝남"을 보인다.
  쥔 탭에서 연 새 탭(로그인 창 등)이 닫히면 그 탭을 연 탭과 고정으로 돌아온다(`BrowserPopups`).
  격자에서는 그리는 칸만 낮은 크기·화질로 받고 브라우저 창 크기는 바꾸지 않는다.
- **창(`BrowserWindowController`, 세션마다 하나):** 머리 줄(상태 알약·제목·주소·기기 버튼·"⋯"·"제어 가져오기/에이전트에게 돌려주기") + 탭 칩 줄 + 화면 + 상태 줄.
  머리 줄은 4pt 격자(줄 32pt, 알약·제어 단추 24pt, 위아래 4·가로 8). 알약은 시스템 글꼴, 글자는 늘 `textPrimary`·상태 색은 아이콘·테두리·옅은 바탕에만
  (에이전트 제어 중 = `agent` 초록, 내가 조작 중 = `human` 중립, 내 조작 필요·넘겨받는 중 = `statusAttention`, 쉬는 중 = `textSecondary`). 제목은 `textPrimary`, 주소는 `textSecondary` 로 따로 두어 모자라면 주소가 먼저 줄어들고, 글자 조각만 남을 만큼 좁으면 숨긴다(`BrowserHeaderFit`).
  제어 단추(`PillButton`)는 가져오기 = `accentFill`+`onAccent`(그 화면의 주 버튼), 돌려주기 = `agent`+`onAgent`, 키보드 포커스 링을 그린다. 아래 상태 줄은 알약이 이미 말한 상태를 되풀이하지 않고 다음에 할 일이나 예외만 쓴다.
  AI 가 이 탭을 쥔 동안 화면에는 초록 테두리 하나만 가만히 둔다(번지는 빛·숨 쉬기·떠 있는 알약 없음 — 제어가 바뀔 때 `Motion.standard` 로 한 번 서서히 나타나고 사라짐, 동작 줄이기면 바로).
  제어 넘김(단추 색·글자)·알약·상태 줄 글은 `Motion.standard` 로 서서히 바뀌고, 탭 칩은 생길 때 서서히 나타나고 사라질 때 `Motion.exit` 로 걷힌다.
  위치·크기는 세션별로 기억(`AgentDeckBrowser-<세션>`). 닫아도(⌘W — 브라우저 창이 앞이면 그 창만) 브라우저·에이전트는 계속 돈다.
  창이 가려지거나(occlusion)·최소화·앱 숨김이면 스트림을 멈춘다.
- **쓰지 않는 브라우저 쉬게 하기(0.9.1):** 브라우저 하나가 메모리를 수백 MB~1GB 넘게 쓰므로, TermModel 이 60초마다
  실행 중 · AI 제어 아님(idle) · 화면에 안 보임(`BrowserWindows.isShown` — 창이 보이고 최소화·가려짐 아님, 또는 도크가 보여 줌) ·
  마지막 사용(`AbxStateReader.lastUsed` = `.used`·`launch.json`·`tabs.json` 중 가장 늦은 수정 시각)이 설정(설정 → 브라우저 →
  "쓰지 않으면 쉬게 하기", 15분/30분[기본]/1시간/2시간/끄지 않음, `BrowserViewOptions.idleRest`) 보다 오래인 세션에
  `abx rest --if-unused-for <초>` 를 메인 스레드 밖에서 부른다(abx 가 writer 자리에서 다시 확인 — 그사이 쓰였으면 쉬지 않음).
  꺼진(dormant) 화면도 본다(셸이 사라져도 엔진·브라우저는 남을 수 있음). 화면을 닫으면 쉬는 브라우저의 탭 기록도 `abx down` 으로 지운다.
  쉬는 브라우저는 웹 탭을 `<세션>.rest.json` 에 남기고 닫히며(프로필·로그인 유지), 상태는 `AbxStatus.resting`. 칸은
  "브라우저를 쉬게 했습니다 · 탭 N개는 켜면 그대로 열립니다" + "다시 켜기"(`abx up [--headless]`, 최대 5분 기다림 — 끊으면 탭이 반만 열린다; 실패하면 "켜지 못함 · 다시 시도"). 에이전트가 abx 를 쓰면 저절로 켜지고
  그 첫 명령은 "쉬다 깨어남"으로 한 번 거절된다(탭 id·ref 가 바뀜). 시험: `AGENTDECK_IDLE_REST_SECONDS=<초>`(5초 간격, debug 출력 `browser-rest`).
- **크기:** 창 크기 = 브라우저 페이지 크기(`Browser.setWindowBounds` — 창 테두리 차이를 재서 더함). 단 AI 가 입력을 쥔 동안(잠금·넘기는 중)은
  페이지 크기를 바꾸지 않고 그림만 비율대로 줄이고 늘린다(AI 가 본 배치·좌표가 동작 도중 바뀌지 않게). 사람 차례·쉬는 중이 되면 맞춘다.
  그림은 따로 둔 층에 비율을 지킨 자리(`ViewportTransform.imageRect`, 마우스 좌표 변환과 같은 자리)로 그린다.
- **브라우저 받기(같은 "브라우저 연결하기"):** 에이전트 전용 브라우저 Chrome for Testing 을 앱 판마다 고정한 판으로 받는다
  (`BrowserCore/BrowserInstaller`, `BrowserRelease.pinned` — 판·주소·SHA-256). 빈 공간 확인(800MB) → 받기(진행률을 사이드바에) →
  SHA-256 확인 → 점으로 시작하는 임시 폴더에 풀기(`ditto`) → 해시가 맞은 것만 격리 속성 제거 → 빈 임시 프로필로 창 없이 한 번 띄워
  DevTools 포트가 열리는지 확인 → 표식 `abx-browser.json`(판·실행 파일·해시) → `<폴더>/<판>` 으로 옮김. 실패하면 임시 폴더만 지운다.
  손수 푼(표식 없는) 같은 판은 띄워 보고 표식만 쓴다. 받기 전에는 설치된 Chrome 을 쓰고, 받은 뒤에는 새로 띄우는 세션부터 쓴다.
  Chrome for Testing 은 스스로 업데이트하지 않으므로 릴리스마다 고정 판을 올린다(docs/RELEASING.md).
- **스킬 연결(사이드바 "브라우저 연결하기"):** 에이전트가 abx 를 알도록 abx 스킬(SKILL.md)을 Claude Code(`<CLAUDE_CONFIG_DIR 또는 ~/.claude>/skills/abx`)·
  Codex(`~/.agents/skills/abx`, 시험용 `AGENTDECK_CODEX_SKILLS_DIR` — `CODEX_HOME` 은 이 폴더를 바꾸지 않는다)에 넣는다(`SessionCore/SkillInstaller`). 내용은 찾은 abx 가 알려 준다(`abx skill` — 그 abx 판에 맞는 것,
  예전 abx 가 모르는 명령으로 브라우저를 띄우지 않게 `ABX_AUTOSTART=0`·빈 세션으로 묻는다). 이 앱이 넣은 폴더에만 표식(`.agentdeck`)을 두고
  그것만 바꾸거나 뺀다(옆 이름으로 옮긴 뒤 다시 확인하고 지움). 링크·표식 없는 폴더(예: abx `scripts/install.sh` 의 개발용 링크)는 사용자 것이라 그대로.
  처음 넣기는 사용자가 누를 때만(사용자 설정 폴더에 새로 쓰는 일). 그 뒤 이 앱이 넣은 것이 지금 abx 와 다르면(앱 업데이트로 abx 가 바뀜)
  앱이 켜질 때 묻지 않고 바꾸고 알린다 — 실행되는 abx 와 에이전트가 읽는 사용법이 어긋나지 않게(바꾸지 못하면 사이드바에 이유와 "다시 시도").
  이미 떠 있는 claude·codex 세션은 새로 시작해야 새 스킬을 확실히 읽는다. 빼기는 앱 메뉴 "브라우저 스킬 연결 해제…"(이 앱이 넣은 것이 있을 때만 보임).
- **Chrome 로그인 가져오기(셸 메뉴 "Chrome 로그인 가져오기…", `ChromeImportWindow` + `BrowserCore/ChromeImport`; "가져오기" 가 이 창의 기본 버튼 — 강조색 `borderedProminent` + Return):** 사용자가 고른 사이트의
  로그인 상태(쿠키)만, 사용자가 누를 때만. 비밀번호·방문 기록은 가져오지 않는다. 사이트 목록은 Chrome 쿠키 파일(`<프로필>/Network/Cookies`, 96 이전은 `<프로필>/Cookies` — 옮기고 남은 옛 파일은 읽지 않는다. 잠겨 있어
  임시 복사본을 읽고 바로 지움)의 도메인·이름만 읽어 묶는다(값은 암호화돼 있어 키체인을 묻지 않음, 기본으로 아무것도 고르지 않음).
  가져올 때 키체인 "Chrome Safe Storage" 를 한 번 묻고(macOS 확인 창) 고른 사이트의 값만 푼다(PBKDF2 → AES-128-CBC, DB 판 24 의
  SHA-256(host) 머리 제거). 만료·분할 쿠키는 뺀다. 푼 값은 메모리에만 두고 CDP `Storage.setCookies` 로 넣는다(브라우저가 자기 방식으로 저장):
  ① 로그인 템플릿(`ad-template` 세션으로 템플릿 프로필을 창 없이 잠깐 띄워 넣고 끔 — 새 화면이 복사해 로그인된 채 시작)
  ② 이미 있는 화면의 프로필(`abx-profiles/ad-*`) 모두: 떠 있으면 그 브라우저에 바로, 꺼져 있으면 그 화면의 abx 세션으로 writer 자리를 잡고
  창 없이 잠깐 띄워 넣고 끈다(다시 띄우면 세션 쿠키가 사라지므로 7일 쿠키, 사람이 조작 중인 화면은 건너뜀).
  "로그인 템플릿 비우기" 는 새 화면만 되돌린다(이미 넣은 화면은 그대로).
  에이전트 프로필은 `--use-mock-keychain` 으로 뜨므로 가져온 쿠키는 macOS 키체인 보호 없이 파일 권한으로만 보호된다(창에 알림).
  시험용 `AGENTDECK_CHROME_ROOT`(가짜 Chrome 폴더) + `AGENTDECK_CHROME_TEST_PASSWORD`(그 폴더를 줬을 때만 쓰는 암호).
- **앱 업데이트와 떠 있는 브라우저:** 앱을 바꾸면 화면의 `abx`(같은 자리의 묶음)는 바로 새 abx 다. 엔진 판이 바뀌었으면 떠 있던 엔진 데몬은
  예전 판이다 — 엔진은 판이 다르면 스스로 다시 띄우며 예전 브라우저를 닫는데, 그러면 열린 페이지가 사라진다. abx 가 먼저 알아채
  (`<세션>.version` ≠ 넣은 엔진 판) 같은 브라우저·프로필로 다시 띄우고(로그인 유지, writer 자리를 쥔 채) 마지막으로 본 탭들을 다시 연다
  (입력 중이던 폼·스크롤은 잃는다). 그 명령은 실행하지 않고 무슨 일이 있었는지로 실패한다(ref·탭 번호가 바뀌어서) — 에이전트가 새로 보고
  다시 한다. 사용자가 조작 중(handoff)이면 다시 띄우지 않고 기다린다("에이전트에게 돌려주기" = `abx resume` 때). 앱 브라우저 창은 새 CDP 주소로 다시 붙는다.
  확인·넣기·빼기는 따로 둔 직렬 큐에서(세션 목록을 막지 않고, 넣기·빼기가 엇갈리지 않게).
- **정리:** 화면을 닫으면 그 브라우저도 끈다(`abx down`, 창도 닫음). 프로필은 남긴다(되살리면 로그인 그대로). 셸만 남고 claude 가 끝난 경우는 그대로 둔다.
- **화면 받기(`BrowserFeed`, 보이는 창만 — 보이는 브라우저마다 CDP 연결 하나, 그 위에 그리는 탭마다 `ScreencastStream`):** abx 상태의 CDP 주소(프로필의 `DevToolsActivePort`)에 앱이 직접 붙어(`BrowserCore/CDPClient`)
  abx 가 마지막으로 본 활성 탭(`targetId`)을 따라(그 탭이 이미 닫혔으면 보던 탭·첫 페이지) `Page.startScreencast`(JPEG q75, 최대 1440×900).
  프레임은 받자마자 확인(ack)하고, 백그라운드에서 풀고, 밀리면 최신 것만 그린다. 탭 이동 중 늦게 붙은 연결은 세대 번호로 뗀다.
  머리 줄의 주소·제목은 보이는 탭의 것(`Target.targetInfoChanged`).
  연결을 끊은 뒤에도 같은 CDP 주소면 마지막으로 안 탭 목록을 기억한다(`BrowserPages` — 닫힌 탭의 넘김 파일이 남아도 칸이 되살아나 붙었다 끊었다 하지 않게).
- **탭 칩(`BrowserTabs`, ego-browser 방식):** 탭이 둘 이상이면 머리 줄 아래에 칩 줄. 탭 목록은 CDP(`Target.targetCreated/Destroyed/InfoChanged`,
  사람이 연 탭도 바로)에 abx 의 `tabs.json`(이름·작업 공간·`openedBy`·`adopted`)을 붙인 것 — 작업 공간마다 묶고(main 먼저, 만든 순서), 사람 탭은 "내 탭"으로 뒤에.
  abx 가 모르는 탭은 사람 탭, Chrome 내부 페이지(chrome://newtab 등)는 뺀다. 이름 앞의 초록 점(`circle.fill`, `agent`) = AI 가 마지막으로 일한 탭(abx 활성 탭), 폰·태블릿으로 보는 탭은 `iphone`·`ipad` 기호.
  칩을 누르면 그 탭을 계속 보여 준다(AI 가 다른 탭에서 일해도 따라가지 않음, "에이전트 따라가기"로 그 작업을 다시 따라감, 고른 탭이 닫히면 저절로 되돌림). 칩 메뉴 "탭 닫기" = `Target.closeTarget`.
  보이는 탭과 고정 여부를 `<stateDir>/<세션>.watch.json`(`AbxWatch` — 고정·따라가는 작업, 모두 보기면 그리는 탭들)에 브라우저마다 쓴다 — `abx done` 은 고정된 탭을 닫지 않고, `abx resume` 은 그 탭에서 이어 간다. 칸을 닫으면 지운다.
- **사람 조작(탭 단위):** "제어 가져오기" = `abx handoff --tab <targetId> --by-user`(에이전트 동작이 다음 단계에서 멈출 때까지 넘겨받는 중, 그 뒤 abx 가 입력 잠금을 푼다),
  "에이전트에게 돌려주기" = `abx resume --tab <targetId> --by-user`(예전 전체 넘김이 남아 있으면 `--all --by-user`. 누르던 버튼·조합 중 글자를 먼저 정리하고 누른 순간부터 입력을 버림). 입력은 보는 탭의 상태(`AbxStatus.control(of:)`)가 `user` 일 때만.
  한 탭을 쥔 동안에도 다른 작업은 계속되고, 상태 줄이 그 작업 이름을 말한다.
  입력은 누를 때 보던 탭에만 보내고, 보는 탭이 바뀌거나 돌려주기 전에 누르던 버튼·조합 중 글자를 그 탭에서 정리한다(`BrowserInputGate`).
  탭 단위 넘김을 모르는 예전 abx(`status --json` 에 `handoffs` 가 없음)에는 예전 말(`handoff <글>`·`resume`)로 부른다(`AbxControl`).
  - `BrowserScreenView`: 마우스(누름·뗌·끌기·오른쪽·가운데·휠·hover, 그림 밖에서 떼어도 떼기 전달) → `Input.dispatchMouseEvent`.
  - 키보드는 macOS 입력기(NSTextInputClient): 확정 → `Input.insertText`(조합 없이 친 ASCII 한 글자는 물리 키 code·VK·Shift 를 지킨 키 이벤트),
    조합 → `Input.imeSetComposition`, 편집 명령 선택자 → 키 + Chrome 편집 명령(실제 수정 키 유지 — ⇧⏎ 가 ⏎ 가 되지 않게).
  - 편집 메뉴: ⌘A·⌘Z·⇧⌘Z, ⌘V(클립보드 글자), ⌘C·⌘X(그림자 DOM·같은 출처 iframe 안 선택까지, 비밀번호 칸은 거절, 잘라내기는 읽기와 지우기를 한 번에).
  - 입력은 `CDPClient.post` 로 부른 순서 그대로 보낸다. 사람이 연 새 탭은 따라가고 사람 제어 중에는 그 탭을 유지한다.
  - **페이지 대화상자**(alert·confirm·prompt·beforeunload): 창 없는 Chrome 은 그리지 않고 누가 `Page.handleJavaScriptDialog` 로 답할 때까지 그 탭이 멈춘다
    (스크립트도, 렌더러가 답하는 DevTools 요청 — `Page.enable`·`Runtime.evaluate` — 도). 답할 수 있는 것은 대화상자가 뜰 때 그 탭에 붙어 Page 를 켜 둔 연결뿐이라,
    그 연결을 떼면 아무도 닫지 못한다(2026-11-26 실제로: 사람이 조작하다 뜬 확인창을 앱이 무시하고 다른 탭으로 옮겨 연결을 뗐고, 그 탭을 다시 누르면 `Page.enable` 이
    시간 초과로 실패해 3초마다 다시 붙기만 하고 화면이 바뀌지 않았다). 그래서 `ScreencastStream` 이 보는 탭의 `Page.javascriptDialogOpening/Closed` 를 받아
    칸 위 카드(`PageNoticeView`)로 보이고 답을 보낸다(사람이 제어를 가진 동안만 — 아니면 "제어 가져오기" 안내). 대화상자가 떠 있는 탭에서 다른 탭으로 옮기면 그 연결은
    떼지 않고 screencast 만 멈췄다가, 돌아오면 그 연결을 다시 쓴다(대화상자가 다른 쪽에서 닫히면 그때 뗀다).
    칸이 가려지거나 최소화돼 멈출 때(pause)도 답하지 않은 대화상자가 있으면 CDP 연결을 끊지 않고 그림만 멈춘다(끊으면 그 연결이 사라져 답할 수 없다). alert 는 엔진(agent-browser)이 스스로 닫는다.
  - **응답 없는 탭**: 붙었는데 `Page.enable` 이 5초 안에 끝나지 않으면(답할 곳 없는 대화상자 등) 실패로 끝내지 않고 그 탭을 보는 채로 "이 탭이 응답하지 않습니다" 카드를 보인다
    (새로고침·탭 닫기). 새로고침(`Page.reload`)은 브라우저가 처리해 막힌 탭도 풀린다 — 대화상자는 취소로 닫힌다. 렌더러가 보내는 Page 알림(이동·읽기)이 오거나, 보는 동안 3초마다 다시 보내는 `Page.enable` 에 답이 오면(이동 없이 풀리는 오래 도는 스크립트) 풀린 것으로 본다
    (screencast 알림은 브라우저가 보내 막혀도 오니 세지 않는다). 막힌 탭(대화상자·응답 없음)에는 계산·크기 맞추기를 보내지 않는다 — 크기 맞추기는 abx writer 자리를 쥐고
    계산을 기다리므로, 그동안 사람 차례가 "넘기는 중"으로 읽혀 카드 단추가 꺼졌다.
- 아직 없는 것: 칩 메뉴(브라우저 끄기·로그인 템플릿으로 저장·빈 프로필로 초기화), 마우스를 올렸을 때 미리보기, 앱이 꺼져 있을 때 닫힌 화면의 브라우저 정리
  (데몬이 맡아야 한다 — 지금은 엔진이 12시간 쉬면 끝남), 후보 창 정확한 자리, 데몬이 브라우저를 미리 띄우기(Codex 기본 샌드박스용).
- 시험: `swift test --filter BrowserCoreTests`(CDP·screencast·좌표·입력 변환·상태 파일 읽기), `BrowserPaneWorkspaceTests`(예전 브라우저 잎 빼기),
  `BrowserBindingTests`. 실제 확인은 위 "시험 앱은 반드시 LaunchServices 로 띄운다" 절차로 띄운 시험 앱에서 `ctl send <화면> 'abx open …'` 뒤
  시험 명령: `browser-open [화면 ID 앞부분]`(⇧⌘B 와 같음)·`browsers`(화면마다 상태, 열린 창마다 주인·보임·스트림·프레임 수·제어·페이지 크기)·
  `action browser-take`·`action browser-give`·`browser-click <css x> <css y>`·`browser-keys <글>`(`\r` = Enter)·`browser-ime 조합|…|확정`·
  `browser-resize <너비> <높이>`·`browser-notice`(화면 위 카드: 제목·글·단추, 꺼졌으면 까닭)·`browser-notice-answer <accept|cancel> [글]`(카드 단추 — 대화상자: 확인·취소, 응답 없음: 새로고침·탭 닫기)·
  `browser-overview`(방식·카드·상태·스트림)·`browser-all`("모두 보기")·`browser-task <이름|main|s1>`(칸 누르기)·`browser-control <take|give>`.
  `browsers` 의 창 줄에 `connects=`(다시 붙은 횟수)·`fits=`(writer 자리를 잡고 크기를 맞추려 한 횟수)·`blocked=`(보는 탭이 막힘)도 찍는다. 시험 앱 창이 다른 창에 가려지면 스트림이 멈추는 것이 정상이다.

## 터미널 그리기 성능

기본은 CoreText/CoreGraphics 다. 세대 번호가 바뀌어도 셀 내용·폭·색/스타일/밑줄·payload 와 행 표시 상태가
정확히 같으면 기존 CTLine 을 재사용한다. 해시 충돌을 피하려고 셀 snapshot 을 논리 값으로 비교한다.
선택·검색 강조·깜박임·링크는 별도 조건이며 글꼴/색/표시 옵션 변경은 캐시를 비운다.
원래 약 60fps 일회성 coalescing 뒤 마지막 렌더와 내용이 같은 행의 무효화를 생략하고, 바뀐 행만 요청한다.
각 행의 rect 는 그 아래 한 행(마지막 행이면 아래 여백)까지 덮어 칸 아래로 넘친 글자·밑줄 잔상을 지운다.
선택이 바뀌면 이전·새 선택이 걸친 행만 다시 그려, 찾기 막대가 출력마다 검색 범위를 다시 적용해도 전체를 다시 그리지 않는다.
캡처가 캐시를 먼저 채워도 창 갱신을 생략하지 않도록 마지막 updateDisplay 의 행 버전과 cache epoch 를 따로 기록한다.
스크롤백·viewport/크기/행 배치 변경·이어진 문단·BiDi·이미지/Kitty 는 보수적인 기존 영역 갱신을 유지한다.
커서·IME·접근성·delegate 알림은 기존 경로를 쓴다. 자세한 조건과 시험은 Vendor/SwiftTerm/PATCHES.md 에 있다.
1차 glyph/좌표 캐시·draw 행 경계·caret clip·minimumDisplayInterval/비포커스 제한 변경은 대형 효과가 작아 모두 철회했다.
Metal 경로는 이 최적화를 쓰지 않는다.

재현기는 `scripts/render-benchmark.py` 다. 별도 bundle ID·데이터 폴더·가짜 CLI 로 띄운 QA 앱 하나에서만 돌리고,
사용 중인 앱·데몬이나 실제 claude/codex 는 건드리지 않는다.

```bash
/usr/bin/python3 <worktree>/scripts/render-benchmark.py full-frame --control <mode 파일> --fps 12 --variant full
python3 scripts/render-benchmark.py sample <QA앱PID> <출력.csv> --seconds 30
```

full-frame 은 실제 PTY 크기를 쓰며 한글·Latin·굵은 글씨·상자 선·256색으로 채운 **대체 화면**을 12fps 로 전송한다.
`full` 은 같은 본문 전체를 다시 보내고 스피너/프레임 번호는 매번, 상태 번호는 2초마다 바꾼다.
`spinner` 는 본문은 처음 한 번만 보내고 이후 두 상태 행만 보낸다. `thirty` 는 전체를 재전송하면서 본문 25행과
두 상태 행을 바꾼다. mode 파일에 `quit` 을 쓰면 셸로 돌아온다.
주 지표는 ps 누적 TIME 차이 / 실제 경과 시간 ×100(한 코어 100%)이고, 전환 뒤 30초 안정화하며 1초 간격 표본을 남긴다.
± 는 회차 평균의 표본 표준편차다. ps %cpu 는 감쇠 평균이라 주 지표로 쓰지 않는다.

대체 화면 시험은 Claude Code 의 `"tui": "fullscreen"` 과 같은 조건이다. 주 화면에 그리는 TUI 는 출력이 스크롤백을 늘리면서
viewport(yBase)가 바뀌므로 내용 비교를 쓰지 못하고 기존 영역 전체 갱신으로 돌아간다. 이 경우 아래 감소 폭을 기대하지 않는다.

결과(2026-10-21, Apple M3 Pro, release, 8pt·321×89칸, 기준 main 4ff2b18 대비). 13pt·6K 화면 조건은 미검증이다.

| 부하 (각 3×30초) | 기준 CPU % 평균±SD | 수정 CPU % 평균±SD | 감소 |
|---|---:|---:|---:|
| 전체 재전송·같은 본문 | 64.10±0.02 | 22.33±0.13 | 65.2% |
| 스피너/상태 두 행만 전송 | 8.77±0.15 | 8.42±0.24 | 4.1% |
| 전체 재전송·약 30% 변경 | 63.53±0.06 | 45.07±0.08 | 29.1% |

새 내용의 조판/그리기와 ANSI 파싱 비용은 남는다. idle(13pt·80×40칸 zsh 프롬프트, 각 5×60초)은
보이는 창 0.89→0.90%·숨긴 창 1.44→1.14% 로 변동폭 안이며 새 반복 타이머/display link 는 없다.
변경 전후 시각 비교(정적·선택·IME·크기 변경·스크롤백)는 픽셀 차이가 없었다.
Metal 은 앞선 작은 시험에서 CoreText 보다 이점이 없어 기본값 전환을 보류한다.

## 자세한 동작

- 셸·claude 는 앱이 아니라 `AgentDeckDaemon` 이 붙잡고 있다. 앱을 끄거나 다시 빌드해도 계속 돌고, 앱을 다시 켜면 그대로 붙는다.
  데몬은 화면도 앱 연결도 없이 60초가 지나면 스스로 끝난다. 재부팅하면 셸·claude 는 끝난다.
- 터미널 격자 앞쪽(왼쪽)에는 `TerminalPaneSurface.gridInset`(8pt, 글꼴 배율을 따름)만큼 여백을 둔다(사이드바를 숨겨도 글자가 창 가장자리·구분선에 붙지 않게). 뒤쪽은 띄우지 않는다(스크롤 막대가 구분선·창 가장자리에 붙어 선이 두 겹으로 보이지 않게). 바탕은 가장자리까지 같은 색으로 칠하고(자기 레이어 배경색으로 — `draw` 로 칠하면 레이어 없는 뷰라 조상 레이어에 그려져 분할 화면의 다른 칸·테두리까지 지운다)
  터미널 뷰만 안쪽에 앉으므로 열 수는 그 폭이 정한다. 띄운 여백을 눌러도 터미널이 받는다(포커스·선택 시작)(세션 화면·작은 터미널 모두 같은 `TerminalPaneSurface`). 커서는 앱 강조색(`accent`, 두 모드)이다.
- 메모리: 앱은 지금 탭에 보이는 화면만 터미널 뷰를 만든다(다른 탭은 데몬이 화면당 최대 2MB 의 지난 출력만 보관).
  그래서 탭이 늘어도 앱 메모리는 거의 그대로다(화면 6개로 나눈 탭도 약 76MB). 실측(M 시리즈, release): 앱 빈 상태 28MB, 화면 보는 중 약 62~65MB(뒤로 보기 2,000줄), 데몬 3~9MB.
  글자가 화면에 찍히는 동안(입력·claude 작업 중)은 macOS 가 그리기용 그래픽 메모리를 약 +130MB 붙였다가, 멈추고 몇 초 뒤 돌려준다.
  창 크기·그리기 방식(Metal 포함)과 무관하고, 빈 창 하나만 띄운 시험 앱이나 iTerm2 도 똑같다(시스템 동작, 새는 것 아님).
- 화면 ↔ 세션 짝짓기: 데몬이 화면의 tty 를 정확히 알고, hook 기록의 tty 와 맞춘다(추측 없음). 셸에는 `TERM_PROGRAM=AgentDeck`, `AGENTDECK_PANE=<화면 ID>` 가 들어간다(예전 이름 `CLAUDE_SESSIONS_PANE` 은 빼서 넘긴다).
- 모양: Ghostty 기본값과 같게 — JetBrains Mono 13pt + Nerd Font 아이콘(`Resources/Fonts`, 앱 안에서만 등록), 배경 #282c34·Tomorrow Night 색, 늘 보이는 스크롤 막대.
  한글은 앱에 넣은 D2Coding 1.3.2(`Resources/Fonts/README.md`, 굵은 글자 포함)로, Ghostty 처럼 소문자 높이를 JetBrains Mono 에 맞춰 그린다.
  Markdown 미리보기(다른 프로세스라 앱에 등록한 글꼴을 못 봄)에는 한글이 있을 때만 같은 파일을 `@font-face` 로 넘긴다.
- 글자 크기(⌘+ ⌘− ⌘0, `ui.json` 의 `fontSize`): 터미널·편집기 글꼴과 함께 앱 테두리도 배율 = 크기 ÷ 13(0.8~1.6, 0.5pt 단위,
  `TermLayout/UIScale`)로 따라간다. 한 곳(`TermAppearance.uiScale`·`scaled(_:)`·`scaledUIFont(_:)`)을 거친다: 탭 줄 높이·글꼴(도구 창 머리 줄·도구 버튼 줄도
  탭 줄 높이를 따라 한 선에 맞음 — 터미널 줄 수가 바뀌면 창 크기를 바꿀 때처럼 데몬에 알린다), 분할 제목 줄, 편집기 상태 줄·편집/미리보기 단추,
  이동 목록(⌘B·⌥F7·⌘O, 열 때마다 새로 만듦), files(줄 높이·들여쓰기·아이콘 — 펼침·고른 줄·맨 위 줄을 지키며 다시 그림), spaces·상태 줄(SwiftUI,
  `UIScaleModel` 이 `\.uiScale` 로 내려 주고 `.uiFont(11)`·`ui(6)` 로 쓴다). 타이머 없이 `fontSizeChanged` 알림으로만 바뀐다.
  SwiftUI 쪽 눈금은 `UIScaling.swift` 에 있다(길이는 늘 배율을 곱해 쓴다): **글꼴 역할** — 이름·경로·브랜치·tty·⌘N·숫자 같은 데이터는 JetBrains Mono
  (`.uiFont(size, bold:)`), 문장·버튼·안내·구역 이름은 시스템 글꼴(`.uiTextFont(size, weight:)`, 기준 `TermAppearance.uiTextFont`);
  **`TypeSize`** 10 보조(caption)·11 둘째(secondary)·12 줄 제목(row)·13 강조(emphasis), 이보다 작은 글은 쓰지 않는다;
  **`Space`** 4pt 격자 4/8/12/16/20/24(xs·sm·md·lg·xl·xxl); **`Motion`** 0.12초(fast, 눌림·마우스 올림·화살표)·0.2초(standard, 접기·펼치기·줄 생김/사라짐·막대)
  ease-out 하나뿐(튕김 없음). `Motion.ease(_:)` 는 손쉬운 사용의 "동작 줄이기"(`accessibilityDisplayShouldReduceMotion`, ToolWindows 와 같은 기준)가
  켜져 있으면 nil — 움직임 없이 바로 바뀐다. 움직임은 보이는 것만 움직이고 동작은 바로 일어난다: 줄 생김·사라짐은 줄 id 집합이 바뀔 때만
  (끌어 놓아 순서만 바뀌거나 글꼴 크기가 바뀌는 것은 그대로), 앱을 켜고 데몬에 연결된 뒤 0.8초가 지나서야 켜지므로 처음 채워지는 목록은 움직이지 않는다.
- Shift+Enter = 줄바꿈(⌥+Enter 와 같은 ESC CR 을 보낸다).
- 되살리기: 화면마다 지금 폴더·claude 세션·claude 실행 옵션(세션 지정 인자 뺀 것, 예: `--dangerously-skip-permissions`)을 배치와 함께 저장한다.
  데몬이 바뀌면(강제 종료·재부팅 뒤 새로 뜸) 사라진 화면을 지우지 않고 "꺼짐"(속 빈 점)으로 남기고, 그 탭을 열 때
  같은 자리·같은 ID 로 셸을 다시 띄워 `claude --resume <세션>` 을 원래 옵션으로 실행한다(대화가 없던 세션·셸은 셸만).
  한꺼번에 다 띄우지 않아 가볍다. 같은 데몬에서 셸·claude 가 스스로 끝난 화면은 Ghostty 처럼 닫힌다.
- Claude Code hook(SessionStart·SessionEnd 와 작업 상태용 hook — 아래 "작업 상태 표시와 알림")은 앱 안의 데몬 실행 파일이 맡는다(`AgentDeckDaemon hook`, AppKit 없이 가볍게 끝남).
  명령은 `[ -x "<경로>" ] || exit 0; exec "<경로>" hook` 형태라 앱을 지우거나 옮겨도 오류 없이 아무것도 하지 않는다
  (0.1 의 가드 없는 형태, 예전 이름 `ClaudeTermDaemon`·`ClaudeSessions` 는 "갱신하기" 대상).
  연결이 안 됐거나 예전 것이면 사이드바 맨 위(머리 줄 아래, 목록 밖에 고정)에 한 줄 알림과 "연결하기/갱신하기" 버튼이 뜬다(알림 버튼은 모두 같은 보통 작은 버튼 — 사이드바는 탐색이라 강조 버튼이 없고 설정 › 연결과 같다. 설명은 "자세히"로 한 번에 하나만 펼치므로 알림 칸이 목록을 다 밀어내지 않는다).
  누를 때만 `~/.claude/settings.json` 을 고치고(백업을 남김), 예전 이름 hook 은 같이 뺀다. hook 이 적는 위치는 위 "이름과 예전 판 이어받기".
- 되살릴 때 이어받는 claude 옵션은 허용 목록(권한·모델·effort·add-dir·MCP·허용 도구 등)만. 처음 질문·`--worktree`·세션 지정은 뺀다.
- 설정 창(⌘,)은 도구 막대 아이콘 탭 넷 — 연결(Claude Code·Codex hook)·브라우저(abx 스킬·전용 브라우저·선명도·해상도·쉬게 하기·Chrome 로그인)·새 세션(아래 기본 옵션)·화면(작은 창 버튼 위치) — 이고 탭을 고르면 창 높이가 창의 지금 폭에서 잰 내용 높이에 맞게 바뀐다(탭 바꿈은 겹쳐 사라짐·나타남, 창 높이는 부드럽게, 동작 줄이기면 둘 다 바로; 화면보다 길면 폼이 스크롤). 각 탭은 시스템 묶음 폼(`Form` + `.formStyle(.grouped)`: 구역 머리·꼬리, 시스템 스위치(작게)·메뉴 Picker, 쪽 제목·색 점 카드 없음)이고 글자는 `TypeSize`·`uiTextFont`(배율을 따라감), 보조 글은 `textSecondary`, 위험한 옵션은 주의 색 스위치 + 기호 경고 줄이다. 마지막 탭은 UserDefaults `AgentDeckSettingsTab` 에 기억한다.
- 새 세션 기본 옵션(설정 창 ⌘,, `term/launch.json`, `TermLayout/LaunchOptions`): + claude·+ codex·폴더 메뉴 "여기서 … 열기"가
  `TermModel.newAgent` 로 `claude <옵션>`·`codex <옵션>` 을 셸에 넣는다. 인자는 화면 짝짓기 때 프로세스 인자에서 다시 읽어
  되살리기 정보(`claudeArgs`·`codexArgs`)에 남으므로, 되살릴 때는 그 세션을 띄운 옵션을 쓰고 지금 기본값은 넣지 않는다(허용 목록에 없는 추가 인자는 빠짐).
  권한 확인 건너뛰기가 켜지면 `--permission-mode` 를, yolo(`--dangerously-bypass-approvals-and-sandbox`)가 켜지면 승인·샌드박스를 넣지 않는다.
  값 목록은 claude 2.1.303·codex-cli 0.162.1 의 `--help` 기준(codex `-a` 는 on-request·never 만 받는다). 파일에 빠진·모르는 칸은 기본값으로 읽는다.
  권한·승인·샌드박스를 건너뛰는 인자(`LaunchDanger`)로 뜬 화면은 spaces 줄에 ⚠, 탭 풍선 도움말에 ⚠ 설명, + 버튼도 기본값이 그러면 모서리에 작은 위험 색 점(폭을 늘리지 않음)·풍선 도움말에 ⚠ 설명, 푸터 설정 톱니는 ⚠.
- 지난 출력을 다시 그리는 동안 터미널이 내는 응답·클립보드 쓰기는 버린다(예전 질의의 답이 지금 claude 입력으로 새지 않게).
- 지난 출력은 앞에서부터 잘리므로 긴 claude 세션은 맨 앞의 대체 화면 켜기(`ESC[?1049h`)가 사라진다. 그대로 다시 그리면
  claude 화면이 보통 화면에 남고 `/exit` 뒤 "Resume this session with:" 가 그 위에 겹쳐 보였다.
  - 데몬: 버리는 바이트만 모드 추적기(`TermWire/TerminalModeTracker`)에 먹여, 남은 출력이 시작하는 시점의 모드
    (대체 화면, 커서 숨김, DECCKM, bracketed paste, 마우스·포커스, kitty 키보드 스택)를 기억하고, 붙을 때 기본값과 다른 것만
    앞에 붙여 보낸다(동기 출력 2026 은 빼고). 데몬이 새로 떠야 적용된다(지금 돌고 있는 데몬의 세션은 그대로).
  - 앱(예전 데몬에도 통하는 대비책): 지난 출력에서 처음 만나는 대체 화면 켜기·끄기가 끄기면 먼저 켜고 그린다.
    하나도 없으면 "대체 화면 상태 모름"으로 표시해, 대체 화면이 아닌데 끄기가 오면 화면을 지우고 맨 위에서 이어 간다(PATCHES.md).
  - 시험용 스위치: 데몬 `AGENTDECK_NO_MODE_PREFIX=1`(앞 모드 안 붙임 = 예전 데몬 흉내), 앱 `AGENTDECK_NO_ALT_FALLBACK=1`(대비책 끔).
- 데몬이 바뀌었는지는 데몬 실행마다 새로 정하는 ID 로 본다(PID 재사용 오판 방지). 만들기·되살리기가 15초 안에 안 되면
  되살리던 화면은 "꺼짐"으로 돌아가고(30초 뒤 다시 시도), 새로 만들던 화면은 빠진다.
- 하위 에이전트(Agent 도구): claude 와 하위 에이전트는 메인 폴더에서 돌고 작업 트리는 경로로만 쓰므로, 하위 에이전트 기록
  (`~/.claude/projects/<폴더>/<세션>/subagents/agent-*.jsonl`) 끝부분에 가장 많이 나온 작업 트리에 그 에이전트를 붙인다.
  작업 트리 줄에 "● 작업 중 N"과 에이전트(설명·종류·띄운 세션)가 보이고, 누르면 띄운 claude 화면으로 넘어가며 마지막 메시지를 펼친다.
  claude 안의 에이전트 화면으로 바로 바꾸는 공식 방법은 없어(키 입력 흉내는 입력 중인 글과 섞일 위험) 띄운 화면으로만 옮긴다.
  가볍게: 10초에 한 번, 최근 15분 안에 바뀐 파일만 끝 64KB 를 바이트로 찾고, 크기가 그대로면 다시 읽지 않는다(실측 첫 훑기 8ms, 이후 1ms).
- 화면 ↔ 세션 짝짓기는 claude 프로세스의 부모를 따라 올라가 화면의 셸을 찾는다(Kiro CLI 처럼 셸을 가상 터미널로 한 겹
  감싸는 도구가 있어도 맞게). 못 찾으면 tty 로 짝짓는다.
- 탭·분할은 Ghostty 처럼 좌우·위아래로 자유롭게 나눈다. 배치는 `term/layout.json` 에 저장돼 앱을 껐다 켜도 그대로다.
  어느 탭에도 없는 화면(예: `ctl new` 로 만든 것)은 새 탭으로 붙는다. 사이에 틈을 끌어 크기를 바꾼다.
  단축키(Ghostty 기본값, 한글 입력 중에도 키 위치로 동작):
  ⌘T 새 탭 · ⌘D 오른쪽으로 나누기 · ⌘⇧D 아래로 나누기 · ⌘W 세션 닫기(셸이 아닌 프로그램이 돌면 묻는다) · ⌘⌥W 탭 닫기 ·
  ⌘[ ⌘] 이전/다음 세션(편집기 화면에선 뒤로/앞으로 — 아래 "코드 이동") · ⌘⌥방향키 그쪽 세션으로 · ⌘⇧↩ 세션 크게 보기/크기 되돌리기 · ⌘⌃= 크기 같게 · ⌘⌃방향키 나눈 선 옮기기 ·
  ⌘K 화면 지우기(터미널만: 화면·뒤로 보기를 지우고 Ctrl-L 전송 — 데몬 replay 버퍼는 안 지워져 탭 전환 후 지운 내용이 다시 보일 수 있음. 후속: 데몬에 replay 비우기 프레임 추가) · ⌘P 세션 빠른 전환 · ⌘⇧[ ⌘⇧] 또는 ⌃Tab ⌃⇧Tab 이전/다음 탭 · ⌘1~8 탭, ⌘9 마지막 탭 · ⌥⇧⌘← ⌥⇧⌘→ 지금 탭을 왼쪽/오른쪽으로 한 칸. 새 탭·분할은 지금 화면의 폴더에서 열린다.
- 세션 다시 시작(메뉴 셸 "세션 다시 시작…"·"탭의 세션 모두 다시 시작…", 세션 줄·탭·분할 제목 오른쪽 클릭): 켜 둔 claude·codex 는 새로 설치된 판으로 저절로 바뀌지 않으므로
  `/exit` 로 끝내고 같은 셸에 `PaneRecipe.resumeCommand`(`claude --resume <세션> <이어받는 옵션>`, codex 는 `codex resume …`)를 넣는다. 화면에 찍히는 "Resume this session with:" 는 옵션이 빠지고 겹쳐 그려질 수 있어 읽지 않는다.
  쉬는 중·완료·오류인 세션만 하고 작업 중·입력 대기·오케스트레이션·상태 모름·대화 파일 없음은 건너뛴다(묻는 창에 까닭). 규칙은 `TermLayout.SessionRestart`, 실행은 `SessionRestarter`.
  키: Ctrl+U ×12(쓰다 만 입력 비우기, 여러 줄 포함) → `/exit` → Enter 를 **하나씩 간격을 두고** 보낸다 — 한 번에 `/exit\r` 를 보내면 claude(2.1.333)가 붙여넣기로 받아 실행하지 않는다.
  끝남 = 화면 앞이 셸이고 끝낸 claude PID 가 사라짐(codex 는 목록에서 사라짐). 그동안 0.5초마다 목록을 받고, 되살리기 정보의 세션을 지키며, 20초 안에 안 끝나면 더 센 방법 없이 실패로 알린다.
  시험: 격리 시험 앱 + hook 을 부르는 가짜 `claude`(입력창·Ctrl+U·`/exit`·붙여넣기 거부 흉내)로 세션 하나·탭 일괄(쓰다 만 입력 포함)·작업 중 건너뛰기를 확인했다. 완료 알림은 `AGENTDECK_DEBUG=1` 이면 `restart-notice …` 로도 찍힌다.
- 탭·화면 옮기기(배치만 바뀌어 셸·claude 는 다시 뜨지 않는다, 터미널·편집기 둘 다):
  탭을 끌어 순서를 바꾼다(끄는 탭이 마우스를 따라가고 다른 탭이 비켜 선다, 조금만 움직이고 놓으면 클릭). 순서는 `layout.json` 에 남고 ⌘1~9 도 따른다.
  탭 줄(`TabBarView`, 높이 32pt·배율): 지금 탭은 화면과 같은 바탕으로 이어 붙고(아래 경계가 그 탭 밑만 비어 있다) 위에 2pt 강조 줄, 제목은 두께 고정(으뜸/보조 글자색만 다름 — 입력 대기 탭도 모양은 그대로, 상태 점만 붉다),
  제목 앞에 상태 점(상태가 없으면 없음. 작업 중은 숨 쉬는 점 — 탭마다 점 레이어 하나에 공용 `setWorkingPulse` 애니메이션이라 탭 줄을 다시 그리지 않는다, 오류는 "!" 도려낸 붉은 점) + 종류 아이콘(claude ✻ 주황·codex ‹› 청록·셸 ›_ 중립·편집기 문서 — 탭의 포커스 화면을 `model.rows` 에서 읽기만 한다. 아이콘은 가로 14 × 세로 12 상자에 맞춰 그린다: ‹› 처럼 넓은 기호는 비율을 지킨 채 줄이고 제목까지 간격은 6pt — 세션 전환도 같은 상자·간격), 분할 수는 `square.split.2x1` + 숫자.
  움직임(`ViewTween`, Motion.standard·exit): 지금 탭 표시가 옆 탭으로 미끄러지고, 탭이 생기면 나머지가 비켜 서며 새 탭이 나타나고, 닫히면 걷힌 뒤 나머지가 당겨진다(끌어 순서 바꾸기·처음 뜰 때·글꼴 배율·동작 줄이기에서는 없음).
  도구 버튼 줄(`DockStripView`)은 분할 컨트롤 모양(고른 칸 = chromeRaised 둥근 바탕 + 으뜸 글자색, Motion.fast 로 섞임). 분할 제목: 포커스 = 강조 1.5pt 테두리 + 으뜸 글자색(두께 고정), 나머지 = border + 보조 글자색(Motion.fast 로 섞임); 임시(미리보기) 편집기는 기울인 제목 + "임시".
  탭을 탭 줄 밖으로 끌어 지금 탭의 화면 위에 놓으면 가장 가까운 가장자리 쪽 절반이 강조색으로 보이고, 놓으면 그 화면을 나눠 탭째(분할 나무 그대로) 들어간다.
  분할 테두리 제목 줄을 끌면 그 화면만 옮긴다: 다른 화면 위 = 그쪽으로 나눠 넣기, 탭 줄 위 = 그 틈에 새 탭(세로 줄로 보임).
  제목 줄 오른쪽 클릭·셸 메뉴 > 새 탭으로 꺼내기. 비게 된 탭은 닫히고 포커스는 옮긴 화면으로. 탭을 누르면 놓을 때 골라진다(끌어서 지금 탭에 합칠 수 있게).
- **탭 줄 = 창 제목 줄 (`MainWindowChrome`·`WindowChrome`, `WindowChrome.swift`):** 메인 창은 `.fullSizeContentView` + 투명 제목 줄 + `titleVisibility = .hidden` 이라 내용이 창 맨 위까지 올라오고 탭 줄이 제목 줄 자리에 앉는다
  (칠해진 제목 줄 띠가 없다). **창 제목 = 고른 세션 이름, 부제 = 그 폴더**(홈은 `~`, 편집기는 파일이 든 폴더, 세션이 없으면 "AgentDeck")를 계속 설정해 창 메뉴·Mission Control 이 읽는다(`WindowChrome.windowTitle`).
  - **신호등 자리:** 왼쪽 도크가 보이면 도크 맨 위의 빈 줄(`DockViewController.windowBand`, 탭 줄과 같은 높이 `TerminalHostController.tabBarHeight` — 이 한 값이 도크 위 여백이다)이 신호등을 품는다(Finder·Xcode 처럼).
    도구 버튼 줄(spaces/files)이 있고 도크가 신호등 옆에 들어갈 만큼 넓으면(`WindowChrome.dockTop`: 도크 폭 ≥ 신호등 오른쪽 끝 + 12 + 칸 폭 + 4) 그 줄이 신호등 줄에 앉고(오른쪽 도크와 같은 규칙 — 버튼 줄이 맨 위 줄) 빈 줄은 없다.
    더 좁으면 빈 줄 아래에 버튼 줄. 도구가 하나뿐이면 왼쪽은 신호등 줄 + 그 도구의 머리 줄, 오른쪽은 머리 줄이 맨 위 줄(탭 줄과 같은 높이로 맞춤). 전체 화면에는 신호등이 없어 빈 줄도 없다.
    도크가 숨었거나 오른쪽에 있으면 탭 줄이 왼쪽을 비운다: `TabBarView.leadingInset = WindowChrome.leadingInset(lightsMaxX, contentMinX, gap 12)` — 탭 줄 시작이 신호등 오른쪽 끝(+12pt)보다 멀면 0, 아니면 모자란 만큼.
    신호등 오른쪽 끝은 `standardWindowButton(.zoomButton)` 의 창 좌표에서 읽고(전체 화면이면 0), 도크를 끌어 접거나 창 크기·전체 화면이 바뀔 때마다 다시 계산한다(`ToolWindowsController.tabBarChanged` ← 호스트 폭 변화·`MainWindowChrome.onChange`).
  - **신호등 세로 가운데:** 시스템 자리는 위에서 6pt(28pt 제목 줄 기준)라 탭 줄(32pt, ⌘+ ⌘− 배율에 따라 커짐) 가운데와 어긋나므로 `MainWindowChrome.positionTrafficLights` 가 세 단추의 세로 자리만 줄 높이 가운데로 옮긴다(가로는 그대로). 큰 글꼴 배율에서 탭 줄이 제목 줄 뷰(28pt)보다 높아지면
    단추가 뷰 밖으로 나가 아래쪽이 클릭을 못 받으므로(탭 줄로 가서 창이 끌린다) 뷰 안에 가둔다(`WindowChrome.lightsTop` — 가운데보다 조금 위). 시스템이 창 크기를 바꾸는 중·전체 화면을 오갈 때 단추를 제자리로 되돌리므로
    단추와 그 부모(제목 줄 뷰)의 틀 바뀜(`NSView.frameDidChangeNotification`)을 직접 들어 레이아웃 도중에 다시 앉힌다(한 프레임도 어긋나 보이지 않게; `didUpdate` 는 안전망, 전체 화면을 오가면 부모가 바뀌므로 그때마다 다시 건다).
    시스템이 창을 처음 보일 때·크기를 바꿀 때 되돌리므로 `didUpdate`·`didResize`·전체 화면 알림마다 자리만 확인한다(같으면 아무것도 안 한다). 전체 화면에서는 건드리지 않는다.
  - **창 끌기·두 번 누르기:** 탭 줄의 빈 곳(신호등 자리·"+" 오른쪽·알약 사이), 왼쪽 도크 맨 위 줄, 도구 버튼 줄의 빈 곳은 `WindowDragging.mouseDown` 이 끌면 `performDrag`, 두 번 누르면 시스템 설정
    (`AppleActionOnDoubleClick` Maximize/Minimize/None, 없으면 `AppleMiniaturizeOnDoubleClick`)대로 확대·최소화·아무것도 안 함(`WindowChrome.doubleClickAction`). macOS 15 의 "Fill"(창 맞춤)은 흉내 내지 않고 확대/축소로 처리한다. 탭·"+"·⌄ 위는 그대로 탭 동작. 제목 줄 영역에서는 창 서버가 앱보다 먼저 창 끌기를 시작하고 `mouseDownCanMoveWindow` 를 보지 않는다 —
    AppKit 이 뷰마다 묻는 비공개 `_opaqueRectForWindowMoveWhenInTitlebar` 가 기본 NSView 에서 빈 사각형이라 탭을 끌면 창도 같이 움직였다(0.10.0–0.10.1).
    그래서 제목 줄에 앉는 직접 그린 뷰(탭 줄·도크 줄·알약·신호등 자리·작은 창 제목 줄)는 이것이 자기 `bounds` 를 돌려주고, 빈 곳 끌기는 위처럼 직접 한다.
    확인: 시험 명령 `hit <x> <y>` 의 `titlebarOpaque=`(NSButton 처럼 자기 크기여야 한다).
  - **빈 화면:** 탭 줄은 탭이 없어도 높이를 가진 채 줄(바탕·아래 경계)만 그린다("+" 는 안 그린다). 알약은 그 줄 안, 안내 글은 줄 아래 영역의 가운데.
- **탭 줄 넘침(`TabBarView`·`TabBarFit.visibleRange`):** 제목은 먼저 최소 24pt 까지 줄어든다. 탭을 ⌄ 로 보낼지는 알아볼 수 있는 폭(제목 48pt + 탭 여백)을 기준으로 가른다: 그 폭으로도 신호등 자리·"+"·알약 자리를 뺀 폭에 안 들어가면
  보일 탭의 이어진 구간만 남기고 나머지는 "+" 오른쪽의 `chevron.down` 단추 메뉴에 둔다. 구간은 가만히 있는다(`previousStart`): 고른 탭이 지난 구간 안이면 그대로, 밖이면
  고른 탭이 보일 만큼만 민다(왼쪽 밖 = 고른 탭이 맨 앞, 오른쪽 밖 = 들어올 때까지 한 칸씩) — 고른 탭은 늘 보인다. 오른쪽 끝에 빈자리가 남으면(탭이 닫히거나 창이 넓어짐) 그만큼만 왼쪽을 더 보인다.
  메뉴 항목 = 모든 탭(종류 아이콘 + 이름 + 상태 글자 + 폴더(고정폭, 홈은 ~), ⌘숫자, 지금 탭에 ✓ — 같은 이름의 탭을 가른다). 고르면 그 탭으로 가고(탭 번호가 아니라 탭 식별 `TabBarView.Tab.id` 로 찾으므로 메뉴가 열린 동안 탭이 닫히거나 옮겨져도 엉뚱한 탭으로 가지 않는다) 탭 줄이 미끄러져 그 탭이 보인다.
  선택된 탭의 강조 줄은 창 윗선에 붙지 않게 1pt 띄우고 양옆을 들인 둥근 2pt 선이다. 단추 풍선 도움말 "숨은 탭 N개 보기". "+" 는 늘 보이고,
  안 보이는 탭은 폭 0 자리(왼쪽에 숨은 것은 맨 앞, 오른쪽에 숨은 것은 보이는 끝)로 두어 끌어 순서 바꾸기·⌘숫자는 전체 탭 번호 그대로 동작한다(보이는 끝으로 끌면 숨은 오른쪽 탭들 앞에 놓인다).
  알약이 탭 줄 안에 앉는 조건의 "최소 폭"은 신호등 자리 + 탭 하나 + "+" + ⌄ 로 바뀌었다(나머지는 ⌄ 가 맡으므로 탭이 많아도 알약이 줄 아래로 밀리지 않는다). 시험: `chrome`(신호등·제목 줄 뷰·탭 줄 왼쪽 비움·숨은 탭),
  `overflow [pick <n>|open <초>]`, `hit <x> <y>`(제목 줄 영역에서 마우스가 닿는 뷰), `mouse down|drag|up <x> <y> [누른 횟수]`, `snapshot-frame <png>`(신호등까지 든 창 그림), `activate`, `zoom-window`.
- 이름은 한 규칙으로 정해 탭·왼쪽 목록·분할 테두리에 똑같이 쓴다(앞의 것이 있으면 그것):
  ① 이 앱에서 직접 바꾼 이름(탭 두 번 클릭, 탭·목록 오른쪽 클릭, 셸 메뉴 > 이름 바꾸기 — 비우면 자동 이름으로)
  ② 사람이 붙인 claude 세션 이름(/rename, `claude -n`). claudec 처럼 `<폴더>@<브랜치>`·`<폴더>-<HHMM>` 로 기계적으로 붙인 이름은 건너뛴다
  ③ claude 가 스스로 붙인 제목(ai-title) ④ 첫 질문으로 지은 제목(Orca 처럼) ⑤ 폴더 이름.
  ④ 는 세션마다 한 번 `claude -p --model sonnet`(설정·hook·MCP·도구·대화 저장 없이, 약 3초)으로 짓고 `term/names.json` 에 둔다.
  짓는 동안은 첫 질문 앞부분을 보여 준다. `AGENTDECK_AUTO_TITLE=0` 이면 부르지 않는다. 실패 이유는 `term/title-errors.log`.
  claude 세션 자체의 이름(`claude --resume` 목록)은 바꾸지 않는다.
- 도구 창(IntelliJ 식): 창 = [왼쪽 도크 | 터미널 | 오른쪽 도크]. 도구는 **spaces**(세션 목록)·**files**(파일 트리)이고(브라우저는 작은 창 — 위 "브라우저"),
  각각 왼쪽·오른쪽·숨김 중 한 곳에 붙는다. 0.11.2 의 **agents** 도구(하위 에이전트 패널)는 없어졌다 — 하위 에이전트는 이제 터미널 영역의 칸이다(아래 "하위 에이전트 칸").
  예전 `ui.json` 에 `agents` 가 들어 있어도 `ToolLayout.init(from:)` 이 모르는 도구 이름으로 건너뛰므로(`ToolID(rawValue:)` 가 nil) 읽기가 깨지지 않고 조용히 무시된다. 한 도크에 둘이 붙으면 위에 도구 버튼 줄(고른 것은 강조색)이 생기고, 보이는 도구가 없는 도크는 접힌다.
  도구 버튼·머리 줄 오른쪽 클릭 = "왼쪽에 두기"·"오른쪽에 두기"(지금 자리에 진짜 ✓)·가리기 — 단축키 글자는 메뉴 막대(보기)에만 둔다. 보기 메뉴에도 있다.
  ⌘⇧E files, ⌘⇧S spaces, ⌘⇧H git: 숨김이면 마지막 쪽에 보이고 고름 → 보이지만 안 골랐으면 고름 → 고른 상태면 숨김(한글 입력 중에도 키 위치로).
  ⌘⇧E 로 열면 트리에 포커스가 가고, Esc 는 터미널로 돌아간다.
  기본값은 spaces·files·git 모두 왼쪽, spaces 를 고른 채로(IntelliJ 의 Project 창 자리, 터미널 폭은 그대로). 배치·고른 도구·도크 폭은 `term/ui.json`
  (없거나 예전·망가진 파일이면 기본값 — git 이 없던 예전 파일은 git 만 기본 자리 왼쪽에 붙는다).
- git(보기 전용, `GitToolController`): 루트는 files 와 같은 규칙(포커스 화면·편집기 파일의 작업 트리 맨 위). 저장소가 아니면 안내만.
  머리 줄: 저장소 이름 · ⎇ 브랜치 ↑올릴 ↓받을(`rev-list --left-right --count HEAD...@{upstream}`) · 새로 고침.
  "변경 사항": `status --porcelain=v1 -z` 를 충돌·스테이징됨·바뀜·새 파일로 나눔(한 파일이 스테이징됨·바뀜 둘 다에 들 수 있다), 줄마다 상태 글자·파일 이름·폴더(이름 바꿈은 ← 옛 경로)·+/− 줄 수
  (`diff --numstat -z`, 스테이징됨은 `--cached`). "이력": `log -n 200`(제목·첫 ref·짧은 해시·상대 시간, 툴팁에 전체 해시·작성자·시각).
  커밋을 펼치면 그 커밋의 파일(`diff-tree -r -z -M --root --name-status`·`--numstat`)을 그때 읽고 기억한다. 해석은 `TermLayout/GitChanges`.
  보이는 동안만 files 와 같은 감시(`FilesWatcher`: FSEvents + .git 색인·HEAD)로 바뀔 때 다시 읽고(1초 이상 간격, 읽는 중이면 끝난 뒤 한 번 더), 펼침·고른 줄·스크롤을 잇는다.
  파일 줄 두 번 클릭·Enter = 비교 창. 오른쪽 클릭: 비교 창 열기·편집기로 열기·경로 복사·커밋 해시/제목 복사·새로 고침. 쓰기(스테이징·커밋·푸시)는 하지 않는다.
- 비교 창(`GitDiffWindowController`, 별도 창): 왼쪽·오른쪽 판 — 스테이징됨 = HEAD ↔ 색인, 바뀜 = 색인 ↔ 작업 트리, 새 파일 = 없음 ↔ 작업 트리,
  충돌 = HEAD ↔ 작업 트리, 커밋 파일 = 커밋^ ↔ 커밋(추가·지움이면 한쪽 없음, 첫 커밋의 부모는 없음). 양쪽은 읽기 전용 편집기 모양(`EditorBaseView`: 줄 번호·문법 색),
  왼쪽 지움 빨강·오른쪽 추가 초록·바뀜 파랑 바탕과 막대, 넣은·지운 자리는 반대쪽에 삼각형. 한쪽을 스크롤하면 다른 쪽 맨 위 줄을 줄 대응(덩어리 안이면 그 첫 줄)으로 맞춘다.
  위 막대: 두 판 이름·경로, "변경 n/m"·[↑ ↓](오른쪽을 가운데로, 왼쪽은 따라온다), 열면 첫 덩어리로. 바이너리·2MB 넘음·읽기 실패는 안내만.
  같은 비교를 다시 열면 그 창을 앞으로. 창의 ⌘W 는 그 창만 닫는다(세션 단축키는 메인 창에서만).
- files: 포커스 화면의 작업 트리 맨 위(작업 트리가 아니면 화면 폴더)를 보인다. 머리 줄에 폴더 이름·브랜치·바뀐 파일 수, 오른쪽에 모두 접기.
  다른 프로젝트 화면으로 포커스가 옮겨 가면 루트가 바뀌고, 펼친 폴더·보던 자리(맨 위 줄·고른 줄)는 루트별로 메모리에만 기억해
  돌아오면 그대로 보인다(루트 12개·루트당 400개까지, `TermLayout/ExpansionMemory`). 루트가 같으면 트리를 다시 만들지 않는다.
  NSOutlineView 로 그리고, 폴더는 펼칠 때 백그라운드에서 읽는다(`.git`·`.DS_Store` 뺌, 폴더 먼저 → 대소문자 무시 이름순, 점 파일은 흐리게).
  두 번 클릭·Enter = 편집기로 열기(아래). 오른쪽 클릭: (파일이면) 오른쪽에 분할로 열기·아래에 분할로 열기, Finder에서 보기·경로 복사·상대 경로 복사·여기서 셸 열기(새 탭).
  편집기 화면이 포커스면: 지금 루트 안의 파일이면 루트를 그대로 두고(상위 폴더를 둘러보다 하위 저장소 파일을 열어도 보던 트리를 잃지 않게),
  밖이면 터미널 화면과 같은 규칙(그 파일 폴더의 작업 트리 맨 위, `TermLayout/FilesRoot`). 도구를 숨겼다 다시 보여도 숨기기 전 루트를 기준으로 한다.
  그 파일을 트리에 드러낸다(위 폴더를 차례로 펼치고 고른 뒤 보이게 스크롤, 다른 폴더는 접지 않음, 여러 줄을 골라 둔 가운데면 고른 것을 그대로).
  여러 줄 고르기(⌘·⇧). 열기 규칙(미리보기·고정·여러 개)은 README "파일·편집기", 배치 계산은 `TermLayout/FileOpening`.
- 편집기: files 에서 두 번 클릭·Enter 하면 지금 화면 오른쪽 미리보기 화면에 연다(탭에 하나, 다음 파일이 그 자리를 바꿔 쓴다 —
  바꿔 쓴 화면은 배치에서 빼고 문서를 닫는다). 미리보기는 `editors` 의 `preview: true` 로 저장되고, 고치면(●) 또는 분할 제목 두 번 누르기·
  "고정"으로 지운다. ⌘두 번 클릭·"새 탭으로 열기"·코드 이동·Markdown 링크는 예전처럼 지금 탭 바로 뒤 새 탭(고정). 이미 열린 파일이면 그 화면으로 간다(나눠 열기도 같음).
  - 터미널과 같은 탭·분할에 들어간다(배치 잎 ID `editor:<UUID>`). 데몬과 상관없어 데몬 목록 맞추기에서 지워지지 않고 셸로 되살리지도 않으며,
    spaces 목록에 나오지 않는다. 연 파일·커서 위치는 `term/layout.json`(`editors`)에 저장돼 앱을 다시 켜면 다시 열린다.
  - 탭·분할 테두리 제목 = 파일 이름, 저장 안 했으면 뒤에 ●. 아래 상태 줄에 줄:열·UTF-8·줄 끝(LF/CRLF)·언어.
  - 단축키: ⌘S 저장(파일 메뉴, 키 위치로 받아 한글 입력 중에도 — ⌘⇧S 는 그대로 spaces), ⌘F 찾기 막대·⌥⌘F 바꾸기·⌘G/⌘⇧G 다음/이전,
    ⌘Z/⌘⇧Z 되돌리기(문서마다 따로, 탭을 옮겨도 이어짐), ⌘X 잘라내기. 되돌리기·잘라내기는 편집기에서만 켜지고, 찾기는 지금 화면 종류로 보낸다.
    ⌘W·⌘D·크게 보기 등 화면 단축키는 편집기에도 그대로(⌘W 는 편집기만 닫음, ⌘[ ⌘] 는 뒤로/앞으로). Enter 는 윗줄 들여쓰기를 잇는다. 줄바꿈 없음(가로 스크롤).
  - 코드 이동(IntelliJ 식, LSP 없이 이름 단위 — 가볍게). 메뉴 **이동**에도 있다. 단축키는 키 위치로 받아 한글 입력 중에도 된다.
    - **⌘B / ⌘+클릭** 선언으로: 커서(누른 곳) 아래 이름의 선언으로 간다. 후보가 여럿이면 작은 목록(종류·코드 줄·상대 경로:줄, ↑↓ ↩ esc·클릭).
      순서: 같은 파일 → import 한 것 → 같은 패키지(별표 import) → 같은 폴더 → 가까운 모듈 → 나머지(시험 코드는 같은 칸에서 뒤로).
      `obj.name` 이면 obj 의 타입을 같은 파일에서 어림하고(`userService: UserService`, Java `UserService userService`, `this.userService`),
      그 타입의 패키지(명시 import → 그 패키지, 없으면 같은 패키지·별표 import)를 후보 파일의 `package` 줄과 맞춰 그 클래스의 멤버(companion 포함)와
      그 클래스 파일의 최상위 선언만 남긴다(맞는 것이 없을 때만 이름 전체 후보로). 같은 이름 클래스가 다른 패키지에 있어도 import 한 쪽으로 간다.
      바로 가는 경우: 후보 하나, `obj.` 없는 참조인데 같은 파일에 하나(위쪽 지역 변수가 먼저), import 로 하나로 정해짐. 선언 위에서 누르면 사용 위치.
      ⌘ 를 누른 채 이름 위에 올리면 밑줄·손가락 커서. 간 곳은 가운데로 보이고 이름이 잠깐 밝아진다.
    - **⌥F7**(⌥⌘F7 도, F 키가 미디어 키면 fn 과 함께 · 메뉴 > 이동 > 사용 위치 찾기 · 선언 위 ⌘B) 사용 위치: 프로젝트의 소스 파일에서 이름이 통째로
      나오는 곳(주석·문자열 밖). 가까운 폴더부터 백그라운드에서 찾고 500곳까지. 지금 파일은 저장 안 한 편집 내용으로. 선언 줄은 "선언" 표시.
    - **⌘O** 심볼로(터미널 화면에서도 — 그 화면 폴더의 프로젝트): 클래스·함수·속성 이름을 낙타 혹으로(`UsrSvc` → UserService, `fBI` → findById).
      찾기 칸은 영문 입력으로 바뀐다(한글 자판인 채로 눌러도 바로). 같은 점수면 타입이 먼저.
    - **⇧⌘O** 파일로(files 트리에 포커스가 있으면 ⌘F, files 머리 줄 🔍 도): files 도구가 보이면 그 루트, 아니면 files 도구와 같은 규칙의 루트에서
      파일 이름을 찾아 files 트리에서 두 번 클릭한 것과 같이 연다(지금 화면 옆 미리보기 — 열면 트리에도 드러난다). 맞추기는 `EditorCore.FileNameSearch`:
      파일 이름에 낙타 혹(`FTC` → FilesToolController.swift), 안 맞으면 대소문자 무시 부분 글(한글 이름 `의록` → 회의록.md),
      `/` 앞은 폴더 경로에 차례로 들어 있어야 한다(`abx/skill`, 끝이 `/` 면 그 폴더 안 전부). 이름 전체·확장자 뺀 이름이 같으면 먼저, 얕은 경로가 조금 먼저.
      빈 칸이면 그 루트에 열어 둔 편집기 파일(최근 것부터). 한글 파일 이름이 있어 입력기는 바꾸지 않는다.
      목록(`FileListStore`): git 이면 `git ls-files -co --exclude-standard`, 아니면 폴더를 걷는다(색인과 같은 폴더를 뺀다, 10만 개까지).
      최근 루트 3개만 들고, 10초 넘은 목록은 열 때 옛 목록으로 먼저 찾고 백그라운드에서 다시 읽는다. 찾기는 백그라운드에서, 새로 치면 옛 찾기는 멈춘다.
    - **⌘[ / ⌘]** 뒤로/앞으로(편집기 화면일 때): 위 이동들로 건너뛰기 직전 자리를 파일을 넘어 기억한다(50개). 기록이 없으면 아무것도 안 한다
      (화면 이동으로 넘기지 않음). 터미널 화면에선 그대로 이전/다음 화면, 화면 이동은 ⌘⌥방향키로도.
    - 색인: 처음 이동할 때 그 프로젝트(git 작업 트리 맨 위, 아니면 파일 폴더 — files 도구와 같은 규칙)만 낮은 우선순위로 만든다.
      git 저장소면 `git ls-files -co --exclude-standard`(.gitignore 따름), 아니면 폴더를 걷는다. build·out·target·node_modules·.gradle·.idea·dist·vendor 등은 빼고,
      1MB 넘는 파일·5만 개 넘는 파일은 뺀다. 홈 폴더·/ 같은 넓은 곳은 색인하지 않는다. 이름은 한 번만 들고 선언은 16바이트 줄로(최근 프로젝트 3개만).
      편집기에서 저장한 파일은 바로 다시 읽고, 다른 디스크 변경은 다음 이동 때(10초에 한 번까지) 파일 목록·수정 시각으로 바뀐 것만. 타이머·감시 없음.
      만드는 동안 ⌘B 는 같은 파일 선언으로 바로 가고(안내 "색인 중…"), 다른 파일이면 다 만든 뒤 간다.
    - 선언 찾기: Kotlin·Java(주력) — class·interface·object·enum(항목)·record·annotation class·data class 주 생성자 속성·companion object·
      확장 함수 `fun String.foo()`·제네릭 `fun <T>`·생성자·필드·상수·typealias. TS/JS·Swift·Python·Go·Rust 는 기본 선언.
      정규식·ctags 없이 손으로 쓴 낱말 훑기(주석·문자열 건너뜀, 중괄호로 타입 몸통 추적). 이름 단위라 같은 이름 메서드(오버로드·다른 클래스)는 목록으로 고른다.
  - 닫기(⌘W·탭 닫기·창 닫기·종료)할 때 저장 안 한 내용이 있으면 저장 / 저장 안 함 / 취소를 묻는다. 묻지 않고 저장하는 일은 없다.
  - 모양: 터미널과 같은 JetBrains Mono·크기·바탕(합자는 끔), 줄 번호 여백, 지금 줄 바탕, Darcula 계열 글자 색.
  - 글자 색(Swift·Kotlin/Java·TS/JS·Python·Go·Rust·JSON·YAML·TOML·Markdown·셸·SQL): 정규식 없이 한 번 훑는 스캐너로
    키워드·문자열·주석·숫자·타입·@속성·키 정도만. 보이는 줄만 칠하고(편집하면 보이는 곳만 다시), 블록 주석·여러 줄 문자열 상태는
    약 8KB 간격 기록에서 이어 훑는다. 500KB 넘는 파일은 색 없이.
  - git 변경 표시(IntelliJ 식, HEAD 와 비교): 추가 초록 막대, 바뀜 파랑 막대, 지움 줄 사이 빨간 삼각형. 열 때 `git show HEAD:<경로>` 를
    한 번(백그라운드) 읽고, 편집 뒤 0.3초 모아 줄 단위 Myers diff(앞뒤 같은 줄은 덜어 냄, 다른 곳 2,000 넘으면 한 덩어리로)를 백그라운드에서.
    추적 안 하는 새 파일은 모두 추가, 무시된 파일·저장소 밖은 표시 없음. 2MB·5만 줄 넘으면 표시 없음. 되돌려 저장 내용과 같아지면 ●도 사라진다.
    덩어리마다 기준 쪽 줄 범위(oldStart·oldCount)도 함께 둔다.
  - 표시 누르기: 막대(그 줄들의 여백 전체)나 삼각형(경계 ±5pt)을 눌렀다 떼면 그 덩어리 아래에 팝오버 — 변경 전 줄(문법 색, 빨간 바탕, 18줄 넘으면 스크롤),
    [↑ ↓](이전·다음 덩어리로 가서 다시 엶)·복사·되돌리기. 되돌리기는 그 덩어리만 기준 내용으로 바꾸는 편집 한 번(⌘Z 한 번으로 취소, 앞뒤 입력과 묶지 않음).
    편집 뒤 표시를 다시 계산하기 전(0.3초)에는 누르지 않는다(덩어리가 글과 어긋날 수 있다). 표시가 다시 계산되면 팝오버는 닫힌다.
  - 변경 전 파일 보기: 바뀐 곳이 있는 추적 파일이면 상태 줄 왼쪽에 [변경 전] 단추(보기 메뉴 "변경 전 파일 보기"도). 기준(HEAD) 글 전체를 읽기 전용으로,
    지운 줄은 빨강·바뀐 줄은 파랑 바탕과 막대, 지금 글에 넣은 자리는 초록 삼각형(문서의 덩어리를 기준 쪽으로 뒤집어 그린다). 열 때 지금 커서 줄의 기준 쪽 줄로,
    돌아올 때 변경 전 화면에서 커서를 옮겼으면 편집 글의 같은 자리로 간다. Markdown 미리보기와는 하나만. 그사이 커밋해 기준이 바뀌면 새 기준으로 다시 그린다.
  - 저장: 같은 폴더 임시 파일에 다 쓴 뒤 이름 바꿔 끼움(원래 권한 유지, 심볼릭 링크는 가리키는 파일에). UTF-8(BOM 있으면 유지), 원래 줄 끝(CRLF 등) 유지.
  - 열지 않는 파일: 앞 8KB 에 NUL(바이너리), 5MB 초과, UTF-8 아님 → 읽기 전용 안내(Finder에서 보기)만.
  - Markdown 미리보기(.md·.markdown·.mdown·.mkd): 여는 건 다른 파일처럼 편집기로. 상태 줄 왼쪽 [편집 | 미리보기] 단추·⇧⌘V·
    보기 > Markdown 미리보기로 그 자리에서 바꾼다. 지금 버퍼(저장 안 한 편집 포함)를 보이고, 디스크에서 바뀌면 다시 그린다(스크롤 유지,
    편집으로 갔다 와도 그 자리). 웹 화면(WKWebView)은 미리보기를 켤 때 만들고 편집으로 돌아가거나 닫으면 버린다.
    변환은 넣어 둔 marked(`Resources/Markdown`, MIT)를 JavaScriptCore 에서 돌리고(실행 중 네트워크 없음), 허용 목록으로 거른 HTML 을
    페이지 스크립트를 끈 웹 화면에 CSP(스크립트·네트워크 막음)와 함께 보인다. 그림은 문서 폴더 안의 것만(원격 그림은 이름표로),
    링크: http·https·mailto 는 기본 앱으로, 로컬 파일은 편집기로(Markdown 이면 미리보기로), #제목은 그 자리 스크롤.
    ```mermaid 블록(flowchart·stateDiagram·sequenceDiagram 등)은 그림으로 보인다: 넣어 둔 mermaid(`Resources/Mermaid`, MIT)를
    미리보기마다 하나 띄우는 보이지 않는 웹 화면(`MermaidRenderer`, 페이지 스크립트 끔·앱 전용 스크립트 세계·CSP 로 네트워크 막음·`securityLevel: strict`)에서
    돌려 라이트·다크 SVG 두 벌을 만들고, 거른 HTML 의 코드 블록 자리에 `data:image/svg+xml` 그림(`<img>`)으로 넣는다(그림 SVG 는 스크립트·바깥 자원 없음,
    화면 모양은 CSS 가 고른다). 처음 그리는 다이어그램은 1.5초까지 기다렸다가 못 그린 것은 코드 블록으로 먼저 보이고 다 그리면 바꾼다.
    문법 오류는 mermaid 오류 문구 + 원래 코드 블록, 한 장이 10초를 넘기면 그 웹 화면째 버리고 실패로 둔다. 그린 결과는 원문 기준 64개까지 앱 안에 둔다(`MermaidCache`).
  - 디스크에서 바뀌면(보이는 편집기는 파일 감시, 앱이 앞으로 올 때·탭을 열 때 확인): 고친 게 없으면 조용히 다시 읽고,
    고쳤으면 배너 "디스크에서 바뀌었습니다 · 다시 읽기 / 내 것으로 덮어쓰기". 그 상태의 ⌘S 는 쓰지 않고 배너로 묻는다.
    처음 열기·다시 읽기는 읽기 전후 지문(수정 시각·크기·inode)이 같을 때만 받아들인다. 최대 3회에도 계속 바뀌면 충돌로 남기고 기존 글을 지킨다
    (처음 열기는 읽기 실패 안내). 저장 지문은 경로를 다시 읽지 않고 직접 쓴 파일의 fd 에서 얻는다.
  - 메모리: 편집기 뷰는 보이는 화면만 만든다. 숨은 편집기 중 저장된 것은 글을 놓고(다시 보일 때 디스크에서 읽음), 고친 것은 메모리에 둔다.
    실측(release, 시험 창 약 2056×1262pt, 그림 저장 끔): 편집기 없을 때 194MB → 파일 5개 열고(숨김) 195MB → 그중 하나 보임 195.4MB(나머지는 창 그림 버퍼).
    4.6MB 파일 하나를 열면 TextKit 배치 때문에 약 +140MB, 닫으면 대부분 돌려준다.
  - 한계: 탭을 옮기면 저장된(깨끗한) 문서의 되돌리기 기록은 사라진다(글을 놓으므로). 같은 파일을 두 화면에 나눠 보기는 없다(이미 열린 화면으로 간다).
    글자 색은 줄 단위 근사(정규식 리터럴 등은 모른다). 큰 파일(수 MB)은 열 때 잠깐 멈출 수 있다.
- files 의 git 색(IntelliJ Darcula 계열): 바뀜·이름 바꿈 파랑, 새로 추가(스테이징) 초록, 추적 안 함 적갈색, 무시됨 흐린 올리브, 충돌 빨강,
  색만으로 구분하지 않게 오른쪽에 M·A·R·U·! 글자. 안에 바뀐 것이 있는 폴더는 옅은 파랑(접혀 있어도 보이게).
  `git status --porcelain=v1 -z --untracked-files=normal --ignored=matching` 를 백그라운드에서 한 번 돌린다(`GIT_OPTIONAL_LOCKS=0` — 색인을 고쳐 쓰지 않음).
  다시 돌리는 때: 보이기 시작·루트 바뀜·FSEvents(루트와 작업 트리 git 폴더, 1초 모음, 무시된 폴더 안 변화와 `.git/objects` 는 거름), 최소 1초 간격.
  git 이 없거나(`/usr/bin/git` 설치 창을 띄우지 않게 실제 git 이 있을 때만) 저장소가 아니면 색 없이 트리만.
- 가볍게: 타이머 없음. files 가 숨겨지면 FSEvents 를 멈추고 트리를 놓는다(펼침만 기억). 창이 가려지거나 최소화되면 감시만 멈췄다가 다시 보일 때 새로 읽는다.
  실측(6K 전체 화면 창, release): 창 그림 버퍼(IOSurface 약 100~107MB)는 상태와 무관. 그 밖에 malloc 은 spaces 만 28~30MB,
  같은 도크에서 files 로 바꾸면 23~25MB(SwiftUI 목록이 화면에서 빠짐), spaces+files 둘 다 보이면 32MB, 이 저장소 폴더 9개를 펼친 뒤(95줄) 37~38MB.
  files 를 보이는 채 쉬는 동안 CPU 는 files 없는 때와 차이가 보이지 않았다(git 은 처음 한 번, 이 저장소에서 약 0.1~0.5초).
- 화면 모양은 herdr 를 참고했다: 어두운 사이드바·탭 줄에 고정폭 글꼴, 나눈 화면마다 테두리와 제목, 포커스 화면은 잉크 블루 테두리.
- **화면 모드(설정 → 화면 → "화면 모드": 자동 / 라이트 / 다크, 기본 자동):** `AppearanceMode`(`TermLayout/Appearance.swift`)를 `ui.json` 의 `appearance` 에 저장한다
  (없거나 모르는 값이면 자동, 자동은 적지 않음). `AppearanceSetting`(싱글턴, 글꼴 크기처럼 처음 읽을 때 파일에서)이 바뀔 때마다 `NSApp.appearance`(자동 = nil, 라이트 = .aqua,
  다크 = .darkAqua)로 바로 적용하고 도구 창 관리자가 저장한다. **창·뷰마다 `.darkAqua` 를 고정하지 않는다**(전부 앱 모양을 상속) — SwiftUI 쪽 `.colorScheme(.dark)` 도 뺐다.
  색은 이름표 `PaletteColor`(어두운·밝은 값 한 쌍, 순수 데이터라 시험한다)에서 나오고, `TermAppearance` 의 앱 색은 모두
  `NSColor(name:dynamicProvider:)`(`NSColor.palette`)라 그릴 때 그 뷰의 effectiveAppearance 로 정해진다(`NSAppearance.isDark`).
  **팔레트는 B2 · Ink refined**(따뜻한 숯 / 종이 중립색, 채도 아주 낮게). **색 하나 = 뜻 하나:**
  - `accent`·`accentText`·`accentFill`·`onAccent` 잉크 블루 = "내 포커스"만(포커스 링, 포커스 분할 테두리·제목, 고른 탭 2pt 줄, 하나뿐인 주 버튼). 앱 강조색이기도 하다(아래).
  - `typeClaude`(주황 ✻)·`typeCodex`(청록 ‹›)·`typeShell`(중립 ›_) = 어느 에이전트인가(아이콘·프로그램 단어·푸터 사용량 이름표). 상태에는 쓰지 않는다.
  - 상태: `statusAttention`(빨강, 내 조작 필요 = 입력 대기 ◉·오류 !)과 `statusDone`(세이지 초록, 결과가 나옴 ●)만 색으로 주의를 끈다.
    `statusWorking`(주 글자색, 숨 쉬는 점)·`statusIdle`(○)·`statusOrchestrating`(점선 ◌)·`statusNone`(흐린 점)은 중립이고 모양으로 구분한다.
  - `warning`·`warnText` 호박색 = 경고와 사용량 70% 이상만(작업 중에는 쓰지 않는다).
  - `danger`·`dangerText`·`dangerFill` 자주색(어두운 모드는 낮은 채도의 연한 자주 `#cf88c8`·`#ab61a5`, 밝은 모드 `#731a8a`·`#8e32a7`) = 안전장치를 약하게 하는 설정 전용(권한 확인·승인·샌드박스 건너뛰기). 설정 › 새 세션의 위험 스위치 켜짐 바탕(`dangerFill`), 그 아래 경고 줄의 ⚠ 기호와 옵션 이름(`bypassPermissions`·`danger-full-access`, 고정폭), 명령 미리보기의 위험한 인자(`dangerText`)에만 쓴다 — 경고 **문장**은 `textPrimary`(문장 전체가 색으로 칠해지지 않게). 빨강(`statusAttention`, 내 조작 필요)·호박(경고)·종류 색과 뜻도 색도 섞지 않는다(ΔE 14 이상 — 잉크 블루 13.5, 어두운 모드의 빨강 10·보조 글자색 12 — 그리고 없앤 연보라 `#c099ff` 와 8 이상, `AppearanceTests.testDangerRoleIsReadableAndDistinct`). 빨강·주황 계열은 `statusAttention`·`typeClaude` 와 구분되지 않아 비어 있는 보라~자주 자리를 골랐다. 적록·청황 색각 이상에서는 잉크 블루와 가까워지므로 색만으로 알리지 않는다(⚠ 기호 + 문장 + 플래그 이름이 항상 함께). 푸터 설정 톱니의 ⚠ 와 세션 줄 ⚠ 는 `danger`, 사이드바 + 버튼에는 글 폭을 늘리지 않는 작은 `danger` 점만 단다(머리 줄이 "+ 새 세션" 으로 접히지 않게).
  - `agent`·`onAgent` 초록 = 브라우저에서 AI 가 조작 중(테두리·알약·커서·AI 칩, 그 위 글자). `human` = 내가 조작 중(중립).
  - 그 밖: `markdownQuote`·`markdownTableStripe`·`markdownHighlight`(미리보기, 불투명), 편집기·git·구문 색은 색조를 그대로 두고 값만 새 바탕에 맞췄다.
  - **대비 하한:** 글자(12pt 이하) 4.5:1, 점·아이콘·포커스 표시 3:1 — 사이드바(`chrome`)·고른 줄(`chromeRaised`)·터미널 바탕 위에서 두 모드 모두(`AppearanceTests` 가 확인).
    `statusDone`·`agent` 는 서로 색 차이가 작아(ΔE 6~7) 모양·자리(8pt 점 vs 브라우저 테두리·알약)로 구분한다.
  - 예전 이름(`TermAppearance.green·yellow·red·cyan·purple·codexColor·claudeColor·agentColor·userColor`)은 `// legacy alias` 로 새 값을 가리킨다 — 화면을 새 이름으로 옮기면 지운다.
  - **앱 강조색(네이티브 컨트롤):** `Resources/Assets.xcassets/AccentColor`(다크 #73a1dc / 라이트 #346aac)를 빌드 스크립트가 `actool` 로 `Assets.car` 에 넣고 Info.plist 의
    `NSAccentColorName` 이 가리킨다(macOS 13 에서도 동작). Mac 강조색이 기본 "다중 색"일 때만 잉크 블루고, 다른 색을 고른 사람은 네이티브 컨트롤에 그 색이 보인다
    (직접 그리는 포커스 표시는 늘 잉크). actool(Xcode)이 없으면 건너뛰고 시스템 강조색 그대로.
  - **작업 중 숨 쉬기(`WorkingPulse.swift`, 곡선은 `TermLayout/WorkingPulseSpec`):** 불투명도 1.0 → 0.55 → 1.0, 한 주기 1.6초(ease-in-out), 크기·색 변화 없음.
    모든 점이 한 시계(애니메이션 `beginTime` 을 주기 배수에 맞춤)를 써서 같은 위상이고, 점마다 CALayer 의 불투명도 애니메이션(GPU)이라 CPU 가 프레임마다 다시 그리지 않는다 — SwiftUI 는 `PulsingDot`(점 하나가 `NSViewRepresentable` 안의 레이어), AppKit 은 `CALayer.setWorkingPulse(_:)`(탭 줄은 작업 중 탭마다 점 레이어).
    **동작 줄이기**(`NSWorkspace.accessibilityDisplayShouldReduceMotion`)가 켜져 있으면 움직이지 않고 불투명도 1.0 으로 가만히 둔다(알림으로 바로 반영).
    앱이 숨겨졌거나 보이는 창이 없으면(가려짐·최소화, `occlusionState`) 멈춘다. 상태가 바뀌면 `WorkingPulse.didChange` 알림을 보내니 AppKit 뷰는 그때 `setWorkingPulse` 를 다시 부른다.
    가장 옅을 때(55%)도 점 대비 3:1 이상(다크 4.6, 라이트 3.6 이상).
  라이트는 다크와 같은 성격(차분한 바탕, 사이드바·탭 줄은 터미널보다 한 단계 진하게, 포커스·상태만 색)으로 맞춘 짝이다.
  **CGColor 로 굳는 곳**(layer.backgroundColor·borderColor, CAGradientLayer·CATextLayer 의 색, NSShadow)은 `NSColor.cg(in:)` 로 받고
  `viewDidChangeEffectiveAppearance` 에서 다시 받는다(작은 창·브라우저 칸·AI 표시 레이어·찾기 막대·이동 목록·편집기 안내/배너·마크다운 미리보기).
  **터미널**은 색을 직접 넣으므로 `TermAppearance.apply(to:)` 가 뷰의 모양으로 `TerminalTheme`(다크 = 바탕 #1c1b1a·글자 #e4e1dc·16색 Ghostty 기본, 라이트 = 종이 바탕 #fdfcfa·글자 #2b2925·Atom One Light 계열 16색(파랑 4번은 #2f68b8),
  밝은 바탕에서 읽히게 7·15번은 어두운 회색)를 넣고, `PaneTerminal` 이 만드는 `ThemedTerminalView`(세션 화면·작은 터미널 모두)가
  `viewDidChangeEffectiveAppearance` 에서 다시 부른다. 스크롤 막대는 뷰의 모양을 따른다. 256색(16~255)은 표준 xterm 값 그대로라 밝은 바탕에서 옅은 색(예: 117·221)은 흐릴 수 있다.
  **편집기** 글자색은 `EditorStyle`(다크 Darcula 계열 / 라이트 IntelliJ Light 계열). **마크다운 미리보기** CSS 는 라이트 + `@media (prefers-color-scheme: dark)` 두 벌을
  한 번 만들어 해시(CSP)를 정하고, 웹 화면이 뷰의 모양을 따라 문서를 다시 읽지 않고 바뀐다. 시험: `appearance <auto|light|dark>`, `settings`(출력에 `appearance=… effective=…`).
  의도적으로 그대로 둔 곳: 브라우저 화면 위 AI 커서의 흰 화살표(페이지 위에 겹치는 마우스 커서 — 페이지 색과 상관없음)와 탭·화면 끌기 덮개(검정 35%).
- 왼쪽 목록은 폴더(git 저장소)별로 묶고, 저장소의 작업 트리(worktree)를 아래에 펼친다(claude 가 만든 `.claude/worktrees/` 는 주황 아이콘). 세션이 없는 작업 트리는 한 줄(이름 + 오른쪽 "세션 없음", 브랜치는 폴더 이름에서 짐작되지 않고 한 줄에 들어갈 때만 — 아니면 풍선 도움말: `GitWorktrees.branchFollowsName`).
  **목록 선택 모양은 하나:** 둘레를 띄운 반지름 6 둥근 `chromeRaised` 채움, 테두리 없음 — 사이드바 줄(4pt 띄움, 짙기로 고른 줄 > 고른 줄을 품은 접힌 줄 > 올린 줄), 파일 목록(`FileRowView`, 같은 모양 + 목록에 키보드 포커스가 있을 때만 왼쪽에 `accent` 2pt 막대), 세션 전환(창 반지름 12 와 같은 중심이 되게 6pt 띄움).
  화면의 폴더는 claude 가 돌면 claude 프로세스의, 아니면 셸의 지금 폴더를 따른다(작업 트리로 옮겨 가면 그 아래로 옮겨진다).
  git 을 실행하지 않고 `.git` 파일만 읽는다. 폴더·작업 트리 줄의 `+`·오른쪽 클릭으로 그 자리에서 claude·셸을 새 탭으로 연다.
  폴더·작업 트리 줄을 누르면(▸/▾) 접고 편다. 접힌 줄 둘째 줄에는 안(작업 트리·세션·하위 에이전트까지)의 상태 합계 — 같은 상태 점 + 수,
  입력 대기·오류는 붉은 테두리로 따로, 화살표 기호(SF Symbol `arrow.turn.down.right`)+수는 일하는 하위 에이전트(예전 `↳N`), 세션 수.
  탭의 세션이 모두 접힌 줄 안에 있으면 ⌘N 힌트가 그 접힌 줄에 대신 보인다. 머리 줄 버튼·오른쪽 클릭으로 모두 접기/펼치기.
  폴더 머리 줄·세션 줄을 끌어 순서를 바꾼다(세션은 같은 작업 트리 안에서만, 다른 칸에 놓으면 무시). 이 순서는 목록에서만 쓰고
  탭 순서·⌘1~9 는 바뀌지 않는다. 새 세션은 칸 맨 뒤에 붙는다. 접힘·순서는 `term/spaces.json` 에 저장한다(묶음은 경로, 세션은 화면 ID).
- 스크롤: 바뀌지 않은 줄은 지난번 그린 결과를 다시 써서 한 번 그리기가 약 1/3 로 줄었다(PATCHES.md).
- 터미널 엔진은 한글 폭·입력 표시를 고친 SwiftTerm 사본(`Vendor/SwiftTerm`, 고친 내용은 `PATCHES.md`).
- 데이터 위치: `~/Library/Application Support/AgentDeck/term/`(소켓·로그). `AGENTDECK_TERM_HOME` 으로 바꿀 수 있다.
- 진단: `dist/AgentDeck.app/Contents/MacOS/AgentDeckDaemon ctl list | new <cwd> [명령] | send <id> <글> | dump <id> | kill <id>`
  (ctl 도 위 규칙대로 데몬을 고른다 — 예전 데몬이 살아 있으면 그것에 붙는다. 시험 땐 `AGENTDECK_HOME` 을 준다)
- 시험 환경 변수는 모두 `AGENTDECK_*`(예전 이름 `CLAUDE_TERM_*` 도 읽는다). 데이터 옮기기 시험은 `HOME=<가짜 홈>` 과
  `AGENTDECK_APP_SUPPORT=<가짜 홈>/Library/Application Support`(Foundation 의 홈 폴더는 HOME 을 따르지 않는다)를 주고 `AGENTDECK_HOME` 은 주지 않는다.
  예전 데몬을 흉내 내려면 main 의 `ClaudeTermDaemon` 을 `git archive` 로 꺼내 scratch 에서 빌드하고,
  **반드시** `CLAUDE_TERM_HOME`·`CLAUDE_SESSIONS_HOME` 을 가짜 예전 폴더로 주어 띄운다(없으면 실제 폴더를 쓴다).
  시험 프로세스는 띄울 때 기록한 PID 로만 끈다(`pkill`·이름으로 찾아 끄기 금지 — 실제 데몬과 실행 파일 이름이 같다).
- **시험 앱은 반드시 LaunchServices 로 띄운다**: 한 번짜리 launchd opener 작업에서 `open -g -n --env AGENTDECK_HOME=… --env AGENTDECK_APP_SUPPORT=… --env HOME=<가짜 홈> --env AGENTDECK_NO_ACTIVATE=1 … <경로>/AgentDeck.app`
  을 실행한다(또는 AgentDeck 화면 밖의 셸에서 실행). `ps -o ppid` 가 1 이고, `lsappinfo` 의 `relatedCoalitionPIDs` 에 사용자 데몬이 없는지 확인한다.
  AgentDeck 화면 안의 셸에서 `Contents/MacOS/AgentDeck` 를 직접 실행하면 그 앱이 사용자 데몬의 coalition 에 들어가,
  그 앱이 끝날 때 loginwindow 가 사용자 데몬과 모든 화면을 강제 종료할 수 있다. 같은 이유로 Dock 에 남은 AgentDeck 아이콘(멈춘·끝난 시험 앱)을
  **강제 종료하지 않는다**. 시험 데몬의 launchd 작업은 시험 폴더로 계산한 이름만 `bootout` 한다(다른 `dev.agentdeck.daemon.*` 는 건드리지 않는다).
- 시험용: `AGENTDECK_SNAPSHOT=<폴더>` 면 1초마다 창 그림(window.png)과 터미널 그림(terminal.png, 실제 배경색)을 남기고,
  `AGENTDECK_DEBUG=1` 이면 보낼 알림(`notify <상태> · <이름> key=…`)·Dock 배지 변화(`dock-badge N`)를 표준 출력에 찍고(`AGENTDECK_NO_NOTIFY=1` 과 함께 쓴다), 분산 알림으로 화면 고르기·메뉴 동작(`action split-right` 등)·입력·단축키(`chord cmd+shift+d`)·
  틈 끌기(`drag`)·마우스 단계별(`mouse <down|drag|up|right> <x> <y>`)·오른쪽 클릭 메뉴 항목 실행(`menu-pick <x> <y> <항목>`)·
  탭·분할 나무(`tabs`)·끌기 좌표(`dragpoints`)·스크롤 속도(`scroll <픽셀> <횟수>`)·줄 캐시 검사(`verify-cache`)·보이는 화면 글 출력(`screen`, 대체 화면 여부 포함)·
  한글 조합 시험을 받는다(그림 저장은 메모리를 더 쓰니 측정 땐 끈다).
  도구 창·files 시험 명령: `tool files|spaces`(⌘⇧E·⌘⇧S 와 같음)·`dock files right|left|hidden`·`tool-select spaces`·`uilayout`·`toolmenu files`·
  `filesroot`(루트·브랜치·감시·git 실행 횟수·읽은 줄 수·고른 줄·맨 위 줄·줄 높이)·`expand <상대 경로>`·`collapse-all`·`open-file <상대 경로>`(두 번 클릭과 같음)·
  `filesmenu <상대 경로>[|<항목>]`·`files-select a|b|c`(여러 줄 고르기)·`files-enter`·`files-scroll <상대 경로>`(맨 위로)·`editor-pin`(미리보기 고정)·
  `font-size <pt>`(⌘+ ⌘− 와 같은 길, 배율 출력)·`footprint`. `tabs` 는 편집기를 파일 이름으로, 미리보기는 뒤에 `~` 를 붙여 보인다.
  spaces 시험 명령: `spaces`(보이는 줄·접힌 줄 합계·저장 상태)·`spaces-toggle g:<묶음 경로>|w:<작업 트리 경로>`·`spaces-collapse-all`·`spaces-expand-all`·
  `spaces-move-group <경로>|<대상 경로>`·`spaces-move-session <화면 ID>|<대상 화면 ID>`(ID 는 앞 4글자로도)·`spaces-drag <group|session> <ID>|<대상>`(끄는 모습만 그림)·`spaces-drag-end`.
  `AGENTDECK_DEBUG_NAME=<이름>` 이면 그 이름의 알림만 받는다(기본 `dev.agentdeck.debug`, 시험 앱을 여럿 띄울 때 서로의 명령을 받지 않게).
  편집기 시험 명령: `open-path <절대 경로>[|right|down]`·`editor-type <글>`(`\n` 줄바꿈)·`editor-select <줄>[:<열>]`·`editor-save`·`editor-undo`·
  `editor-state`·`editors`·`editor-answer <save|discard|cancel>`(다음 저장 확인 창 대신 쓸 답)·`editor-banner <reload|overwrite>`·`editor-find`·`editor-snap <png>`.
  세션 이동 시험: `action next-attention`·`switcher <이름·폴더>`·`popup`·`popup-key <up|down|enter|esc>`. `chord cmd+j|cmd+p`는 실제 단축키 경로(⌘K 는 화면 지우기).
  터미널 찾기 시험: `terminal-find <글>`·`terminal-find-state`(개수·선택 문자열·칸·스크롤)·`terminal-find-case on|off`·`terminal-find-close`. `terminal-click`은 터미널 가운데에 실제 마우스 이벤트를 넣고, `pane-find-menu`는 찾기 메뉴의 켜짐을 출력한다.
  창 포커스 시험은 `settings key`·`main-key`, 메뉴 실행 경로는 `pane-find-menu-action pane-find`를 쓴다.
  이동 시험 명령: `goto [<줄>:<열>]`·`usages [<줄>:<열>]`·`symbol <글>`·`file [<글>]`(⇧⌘O)·`popup`(목록 내용)·`popup-key <up|down|enter|esc>`·
  `cmd-click <줄>:<열>`·`cmd-hover <줄>:<열>`(밑줄 확인)·`nav-back`·`nav-forward`·`nav-state`·`index-state`·`index-build <루트>`(색인 시간·메모리).
  git 시험 명령: `tool git`·`gittool`(머리·줄 목록)·`git-open <줄 번호>`(두 번 누르기)·`git-diff-state`·`git-diff-go <덩어리>`·`git-diff-snap <png>`·`git-diff-close`.
  변경 보기 시험 명령: `editor-base [on|off|toggle]`·`editor-change <번호> [revert|next|prev|close]`(번호 없이 = 표시 누르기)·`editor-change-state`(덩어리·누를 자리·여백 창 좌표·팝오버 내용)·`editor-change-snap <png>`(팝오버 그림).
  미리보기 시험 명령: `editor-preview [on|off|toggle]`·`editor-preview-state`·`editor-preview-html <파일>`·`editor-preview-snap <png>`·
  `editor-preview-js <식>`(앱 쪽 세계에서 실행)·`editor-preview-raw`(거르지 않은 HTML — CSP·스크립트 끄기만으로 막히는지 확인).
  상태 모양 시험 명령: `fake-session-states [off]`(디버그 빌드에서만 컴파일 — 지금 화면들의 종류 claude·codex·셸과 상태 일하는 중·기다림·오류·완료·쉼·오케스트레이션을 돌아가며 메모리에서만 덧씌운다. 저장·진짜 실행·네트워크 없음, 되살리기 정보는 건드리지 않는다. 사이드바·탭·전환기의 아이콘·점 모양 확인용, 알림은 `AGENTDECK_NO_NOTIFY=1` 로 끈다).
  상태 줄 시험 명령: `fake-footer <장면[,장면…]|off>`(디버그 빌드에서만 컴파일 — 상태 줄 입력을 메모리에서만 덮어쓴다: `normal`(사용량 36/61·12/20%)·`update`·`error`·`failed`·`connecting`·`limited`·`usage-high`(70%↑ 호박·90%↑ 빨강)·`usage-none`·`usage-stale`·`usage-claude-only`).
  종료 시험 명령: `quit`(⌘Q 와 같은 길 — 데몬·화면이 앱과 따로 남는지 볼 때).
  배포 시험 명령: `alert-answer <번호…>`(다음 확인 창들에서 누를 버튼, 0 = 첫 버튼 — 디버그 중엔 확인 창을 띄우지 않고 내용을 찍는다)·
  `update-state`·`update-open`·`hooks-state`·`settings`(설정 창, 창 번호·탭)·`settings-tab <connections|browser|sessions|screen>`(설정 창 탭 고르기)·`float-corner <top|bottom>`·`settings-snap <png>`·`chrome-import snap <png>`(가져오기 창 그림)·`launch-options [<JSON>]`(기본 옵션 보기·바꾸기)·
  `launch <claude|codex> <폴더>`(+ 버튼과 같은 길 — 시험 땐 셸 PATH 맨 앞에 인자만 찍는 가짜 claude·codex 를 둔다)·`rows`(인자·⚠ 포함)·`appmenu`(앱 메뉴 항목·켜짐)·`menu-dump [<메뉴 제목>]`(메뉴 막대 전체 — 단축키·✓·꺼짐·풍선 도움말, 윈도우 목록·서비스는 시스템이 채운 그대로)·`context-menu <x> <y>`(그 자리 오른쪽 클릭 메뉴, SwiftUI 것 포함)·`browser-display-menu`(별도 창 "⋯" 메뉴)·`fonts`(실제로 잡힌 글꼴 파일)·
  `location`(데이터 위치·모드 standard/legacy/custom·연결·화면 수·꺼진 화면 수; 옮기기는 `alert-answer 0` 뒤 `action relocate-data`). `AGENTDECK_FAKE_LATEST=v0.3.0` 이면 gh 대신 그 태그를 최신 릴리스로 본다.
  `CLAUDE_CONFIG_DIR=<폴더>`·`CODEX_HOME=<폴더>` 로 hook 을 넣고 빼는 설정 파일을, `AGENTDECK_CODEX_SKILLS_DIR=<폴더>` 로 Codex 스킬 폴더를 시험 폴더로 돌린다(실제 `~/.claude`·`~/.codex`·`~/.agents` 를 건드리지 않게 — 앱은 시작할 때 자기가 넣은 스킬을 새 판으로 바꾼다).
  `AGENTDECK_NO_ACTIVATE=1` 이면 켤 때도 창을 열 때도 앞으로 나오지 않는다(쓰고 있는 다른 앱의 포커스를 뺏지 않게, 시험용 — Dock 에 없는 앱으로 뜨고 창은 뒤에 둔다).
  `open` 에 `-g` 를 꼭 준다: 없으면 이 값과 상관없이 LaunchServices 가 뜨는 앱을 맨 앞으로 가져온다. `activate`·`window-focus`·`window-front`·`browser-front` 는 사용자가 맥을 쓰는 동안 부르지 않는다.
  이때와 `AGENTDECK_SNAPSHOT` 일 때는 창이 뒤에 있어도 files 감시를 멈추지 않는다.
  실제 창은 `screencapture -l <창 번호>` 로 찍을 수 있다(층 그림은 SwiftUI·글자가 빠지는 일이 있다).

## 하위 에이전트 칸(agentpane)

claude 가 띄운 하위 에이전트(Agent 도구) **하나가 칸(split pane) 하나**다. 칸은 터미널 영역의 분할 나무에 잎 `agentpane:<UUID>` 로 들어가고 herdr·Orca 처럼 테두리·제목·크기 조절을 갖는다.
하위 에이전트는 PTY 가 없고 기록이 `~/.claude/projects/<폴더>/<세션>/subagents/agent-<id>.jsonl` 에 실시간으로 쓰인다(`agent-<id>.meta.json` 에 설명·종류·finished).
칸은 기록을 읽기 전용으로 보여 줄 뿐 세션이 아니다 — 0.11.0 에서 하위 에이전트가 메인 세션처럼 보여 싫다는 말이 있었으므로 아래 "세션처럼 보이지 않게"를 지킨다.

- **레시피**(`TermLayout/SplitTree.swift`): `Workspace.agentPanes: [String: AgentPaneRecipe]`(잎 ID → `transcriptPath`·`description`·`agentType`·`ownerPaneID` = 부모 세션 칸의 잎 ID).
  layout.json 의 `agentPanes` 키에 저장하고 `decodeIfPresent` 로 읽어 키가 없는 예전 파일도 읽힌다. `AgentPane`/`LocalPane` 이 이 잎을 데몬 화면으로 보지 않아
  `reconcile` 이 지우거나 꺼진 화면으로 두거나 되살리지 않는다. 읽을 때 레시피가 없거나 부모 칸이 배치에 없는 칸은 뺀다(망가진 파일).
- **배치**(`Workspace.openAgentPane`, 순수 로직이라 `AgentPaneTests` 가 시험): 사이드바 하위 에이전트 줄을 누르면
  ① 같은 기록 파일의 칸이 이미 어느 탭에 있으면 새로 만들지 않고 그 탭으로 가서 그 칸에 포커스한다.
  ② 부모 세션 칸이 있는 탭에 붙인다 — 그 탭에 같은 부모의 하위 칸이 없으면 **부모 칸을 오른쪽으로**, 있으면 그 하위 칸들 중 **마지막 칸을 아래로** 나눈다(오른쪽 한 줄에 위아래로 쌓인다). 아래로 쌓을 때마다 그 줄(그 부모의 하위 칸만 든 갈래)을 같은 높이로 맞춘다(`SplitNode.equalizing(exactly:)` — 칸을 옮겨 줄이 흩어졌으면 그대로). 새 칸에 포커스하고 크게 보기는 푼다.
  ③ 부모 칸이 어느 탭에도 없으면 지금 탭의 포커스 칸 오른쪽에 붙이되 `ownerPaneID` 는 부모 세션 칸 그대로 둔다(탭이 하나도 없으면 새 탭).
- **세션처럼 보이지 않게**: 하위 칸에 포커스가 있어도 탭 제목·아이콘·폴더·창 제목·상태 점은 부모 세션 것이다 — `Workspace.sessionPane(of:)`(칸 → 부모 칸)로 정한다.
  `TermModel.paneLabel`(→ `tabTitle`·창 제목)·`TerminalHostController.updateTabBar`(아이콘 종류)·`folder(of:)` 가 이를 쓰고, 탭 줄의 칸 수 배지에는 세지 않는다.
  `TermModel.focusedSessionId`(포커스가 하위 칸이면 부모 세션)가 `focusedRow`·사이드바 선택 표시·브라우저 따라가기·알림의 "보고 있음"·이름 바꾸기에 쓰인다.
  세션 전환기(`SessionSwitcher.swift` 의 `sessionTargets`, 다음 확인 순환도 같은 목록)와 ⌘숫자(`Workspace.numberShortcut`)는 하위 칸을 건너뛰고, 사이드바 세션 목록은 데몬 화면(`rows`)만 보이므로 칸이 나오지 않는다.
  칸 머리(테두리 제목)는 "↳ <설명> · 작업 중|완료"(`TermModel.agentPaneHead`, `PaneTitle.trail`) — 대화 내용은 `AgentTranscriptView`(머리 줄 없이 기록만)이 그린다.
  "작업 중·완료"는 `agentActivities` 의 `isRunning` 이며 보이기만 한다(`PaneRow.status`·알림·Dock 배지·"봤음"과 이어지지 않는다). 목록을 한 번도 못 받았으면 상태는 적지 않는다.
- **보통 칸처럼**: 경계 끌기(크기 조절)·제목 줄 끌어 옮기기·"새 탭으로 꺼내기"·⌘[ ⌘] 포커스 이동·⌘F(칸 안 글 찾기)가 다른 칸과 같다. ⌘W 는 그 칸만 닫는다(묻지 않고 데몬도 건드리지 않는다).
  **부모 칸이 닫히면**(⌘W·탭 닫기·세션 종료로 `reconcile` 이 잎을 뺄 때 모두 `Workspace.forget(pane:)` 을 거친다) 같은 `ownerPaneID` 의 하위 칸도 함께 닫고 레시피를 지운다(칸을 먼저 빼 포커스가 부모의 옆 칸으로 간다).
  닫힌 칸의 레시피는 남기지 않는다. 부모가 꺼진 화면(dormant)으로 남을 때는 칸도 남는다.
- **메모리**: 보이는 탭의 하위 칸만 뷰·읽기 상태를 만든다(`TerminalHostController.agentViews`). 탭이 가려지면 `render()` 가 `unload()` 로 `AgentTranscriptTail`·1초 타이머·글을 모두 놓는다.
  읽기는 `SessionCore.AgentTranscriptTail` 이 파일 끝을 따라 읽는다 — 처음엔 끝 512KiB 만(줄 중간에서 시작했으면 첫 줄을 버림), 그다음은 늘어난 바이트만.
  처음 읽기(JSON 풀기)는 메인 스레드 밖(`AgentTranscriptView.loadQueue`)에서 하고 끝나면 채운다 — 칸이 붙는 순간 화면이 멈칫하지 않게. 그 사이 칸이 빠지거나 다시 읽으면 늦은 결과는 버린다(세대 번호).
  같은 탭에서 칸 구성이 바뀌면(하위 칸·분할·닫기) `TerminalHostController.render` 가 분할 영역을 짧게 겹쳐 바꾼다(`crossFadeNextChange`, Motion.standard — 동작 줄이기면 바로). 탭 이동·경계 끌기는 바로.
  줄바꿈이 오지 않은 끝 줄은 다음 읽기까지 쥐고 있고, 파일이 줄면 처음부터 다시 읽는다. 최근 400 항목만 둔다 — 이어 읽는 동안은 500 개까지 두었다가 한꺼번에 400 으로 줄여, 넘칠 때마다 전체를 다시 그리지 않는다(`poll()` 은 `.none`/`.appended`/`.reset`).
  `type` 이 user·assistant 인 줄만 JSON 으로 푼다 — `api-request*`·`attachment` 줄은 바이트 앞부분만 보고 버린다. 항목은 질문·글·도구(이름 + 한 줄 요약)·결과이고 thinking 은 건너뛴다.
  결과가 비어 있으면(REPL·백그라운드로 띄운 도구) 줄만 늘리므로 뺀다(실패는 남긴다). 창이 가려지거나 최소화되면 타이머가 돌아도 읽지 않는다.
  목록은 사이드바가 이미 훑은 `TermModel.agentActivities`(`SubagentScanner` 가 10초에 한 번, 최근 15분 안에 바뀐 기록만)를 그대로 쓴다 — 칸이 따로 훑지 않는다.
- **⇧⌘A / 보기 > 하위 에이전트 칸**(`TermModel.toggleAgentPanes`, 동작 이름 `agent-panes-toggle`): 지금 탭에 하위 칸이 있으면 모두 닫는다. 없으면 포커스된 세션의 하위 에이전트 중
  작업 중인 것을 모두(최근 순, 최대 `AgentPaneChoice.maxOpen` = 4개 — `AgentPaneChoice.pickAll`), 작업 중인 게 없으면 가장 최근 것 하나를 위 배치 규칙으로 한 번에 연다(배치를 한 번만 바꾼다). 열 것이 없으면 `NSSound.beep`.
- **끝나면 닫힘**(`AgentPaneAutoClose.step`, `TermModel.closeFinishedAgentPanes`): 하위 에이전트 목록이 바뀔 때마다, 작업 중으로 본 칸의 에이전트가 끝났으면(목록에서 사라진 것 포함)
  `agentPaneCloseDelay`(3초) 뒤 그 칸을 닫는다(그 사이 다시 작업 중이면 둔다). 이미 끝난 에이전트를 열어 둔 칸은 닫지 않는다 — 읽으려고 연 것이므로.
- **Codex**: 기록 파일이 없다(`transcriptPath == nil`) — 칸을 만들지 않고 사이드바의 "마지막 메시지 펼치기"(줄 아래로 펼침)를 그대로 쓴다. 줄을 눌러도 같다.
  사이드바 오른쪽 클릭 메뉴: "칸으로 보기"(claude 만) · "마지막 메시지 펼치기".
- **예전 판과의 호환**: 0.11.0~0.11.1 의 분할 잎 `agentview:<UUID>`(+ `agentViews` 키)는 계속 읽을 때 뺀다(`LegacyAgentViewPane` — 옆 화면이 그 자리를 채우고 잎만 있던 탭은 사라진다).
  0.11.2 의 오른쪽 하위 에이전트 패널(agents 도구)은 없어졌고 `ui.json` 의 `agents` 설정은 읽을 때 무시된다(위 "도구 창").
- **시험 명령**(`AGENTDECK_DEBUG=1`): `open-agent-view <기록 경로>[|<설명>[|<종류>]]` 는 포커스된 세션 칸을 부모로 칸을 연다(사이드바 줄을 누른 것과 같은 배치, 가짜 에이전트 없이 레시피를 바로 만든다).
  `agent-views` 는 하위 칸마다 한 줄 — 잎 ID·`owner=`(부모 칸)·`tab=`·`path=`·`head=`(머리 글)·`loaded=`(뷰가 읽는 중인가)·읽은 항목 수(`entries=`, 뷰가 없으면 `-`)·타이머 — 와 끝줄 `panes=`·`views=` 합계.
  `toggle-agent-panes`(⇧⌘A 와 같음). `tabs` 는 칸을 `agentpane(<기록 파일>)` 로 보인다.

## 칸 사이 오케스트레이션(`agentdeck` 명령)

herdr 의 `herdr agent prompt <칸> "지시" --wait` 처럼 한 칸의 claude(지휘)가 다른 칸의 claude·codex(작업)에 일을 시키고 끝나길 기다리고 결과를 받는다.
herdr 와 달리 결과 글을 돌려주고, 대기 규칙의 함정 둘(아래)을 도구가 알아서 피한다. 사용법은 README, 에이전트용 안내는 `Resources/agentdeck-orchestrate/SKILL.md`.

- **배치**: 명령은 `AgentDeckDaemon` 의 하위 명령 `cli`(`Sources/AgentDeckDaemon/Cli.swift`, 데몬 연결 `DaemonLink.swift`)다. 실행 파일 이름이 `agentdeck` 여도 같다(`main.swift`).
  앱 묶음의 `Contents/Helpers/agentdeck` 는 `../MacOS/AgentDeckDaemon` 으로 가는 **상대 링크**다(`scripts/build-term-proto.sh`). 셸 래퍼가 아닌 까닭:
  Helpers 는 코드 위치라 서명 안 된 스크립트가 있으면 `codesign --verify --deep --strict` 가 실패하고, 스크립트 서명은 확장 속성에 들어가 배포 zip(`ditto --noextattr`)에서 사라진다.
  링크는 서명할 것이 없고 앱 서명이 봉인한다(순서: 링크·스킬 → AgentDeckDaemon 서명 → 앱 서명 → `--deep --strict` 점검과 `agentdeck help` 실행 점검).
- **칸 환경**(데몬이 만드는 모든 칸, `Sources/AgentDeckDaemon/main.swift` `environment(for:)`): `AGENTDECK_PANE_ID=<칸 ID>`(기존 `AGENTDECK_PANE` 도 그대로 — hook 이 읽는다)와
  PATH 앞에 `term/bin`(abx 와 같은 폴더, `CliBinding.installShim` 이 데몬이 뜰 때 `agentdeck` 스크립트를 놓는다 — 묶음의 `Helpers` 를 그대로 넣으면 엔진 실행 파일까지 보이므로 abx 와 같은 방식).
  이미 떠 있는 칸은 그때의 환경 그대로이므로 **새로 띄운 칸부터** 쓸 수 있다. 앱을 바꿔도 떠 있던 **예전 데몬**이 만드는 칸에는 둘 다 없다 — 데몬이 `DaemonState.features` 에 `cli`(`cliFeature`)를 싣고,
  앱은 `daemonHasBrowser` 와 같은 방식으로 `daemonHasCli` 를 읽어 설정 → 연결("에이전트끼리 일 시키기")·사이드바 안내에 "데몬 재시작이 필요"(브라우저와 같은 문구·자리)를 띄운다. 명령은 `new` 에서 예전 데몬이면 그 칸에 `agentdeck` 가 없다고 stderr 로 알린다(list·send·wait 등은 데몬 프로토콜이 같아 그대로 된다). 앱 밖 터미널은 설정 → 연결의 "터미널에서도 agentdeck 쓰기"(`~/.local/bin/agentdeck` 링크 — `CliLinkInstaller`:
  이 앱을 가리키는 링크만 고치고 지우며, 이미 다른 파일이 있으면 덮지 않는다)나 수동 `ln -s /Applications/AgentDeck.app/Contents/Helpers/agentdeck ~/.local/bin/agentdeck`.
- **데이터 위치**: 데몬·hook 과 같은 규칙(`DataLocation`, `AGENTDECK_HOME` 등)을 그대로 따른다. 시험은 `AGENTDECK_HOME=<임시>` 로 데몬과 명령을 함께 띄운다.
- **앱이 꺼져 있어도**: list·status·send·wait·ask·read·close·new 는 데몬 연결과 데이터 폴더(hook 기록)만 쓴다. 데몬이 없으면 "앱을 한 번 켜 달라"며 실패한다(명령이 데몬을 띄우지는 않는다 — launchd 작업은 앱이 만든다).
- **상태 공유**(`SessionCore/PaneStates.swift`): 앱의 `makeRows` 가 하던 화면 ↔ 세션 짝짓기(화면 ID → 부모 프로세스 계보 → tty)·codex 짝짓기(`CodexScanner`, 앱에서 옮김)·작업 폴더·
  `WorkStateRules.effective` 보완·백그라운드 일 확인을 `PaneStateReader` 로 옮겨 앱(`TermModel.makeRows`)과 명령이 **같은 코드**를 쓴다. 하위 에이전트 훑기(`SubagentScanner`·codex 자식)도 `AgentActivityScanner`로 옮겼다.
  이름도 `PaneNaming`(직접 바꾼 이름 → 사람이 붙인 대화 이름 → Claude 제목 → 첫 질문 → 폴더)을 같이 쓴다. 명령은 읽기만 한다(codex 짝짓기 기록 `codex-bindings.json` 은 앱만 쓴다).
  앱 메모리에만 있던 "본 완료"는 `term/seen.json`(`SeenStore`)에도 남기고 앱이 켤 때 읽어 이어 가므로(앱을 껐다 켜도 이미 본 완료는 쉬는 중) 명령과 앱의 "쉬는 중" 판단이 같다.
  이름은 비싸다(claude 대화 파일을 읽음) — 명령은 `names.json` 의 저장된 이름(직접 바꾼 이름·첫 질문으로 지은 이름, `PaneNaming.storedName`)을 먼저 쓰고, 칸을 이름으로 지정했는데 못 찾을 때와 `list`·`status` 에 이름이 없을 때만 대화 파일을 읽는다(`Observer.completeNames`).
  `wait` 의 반복 관찰은 이름을 아예 정하지 않는다. 앱의 임시 셸(`ScratchPane`)은 목록·지정에서 뺀다. 한계: 저장된 이름이 있으면 대화 파일의 `claude -n` 이름보다 먼저 보이므로 드물게 앱 표시와 다를 수 있다.
- **상태 값**(`PaneState`): working(작업 중 — 오케스트레이션 중 포함, 하위 에이전트 수는 별도 칸) · waiting · done · idle · error · dormant(layout.json 의 꺼진 칸) · unknown(claude·codex 인데 상태 hook 이 없음 — 연결 전).
  셸은 hook 이 없어 앞에서 도는 프로그램으로 본다(셸 프롬프트면 idle, 다른 프로그램이 돌면 working) — 셸 칸에 명령을 보내고 `wait` 할 수 있다.
- **wait**(`WaitMachine`, 시간·관찰만 받는 순수 로직): 지시 **전**의 관찰을 기준으로 삼고 칸마다 "시작을 봄"을 먼저 요구한다.
  함정 1 — 사용자가 안 본 완료(done)는 앱에서 idle 로 안 바뀌므로 idle 만 기다리면 영원히 기다린다 → done·idle·waiting·error 모두 끝으로 센다.
  함정 2 — 지시 직후는 아직 idle·done 이다 → working 을 보거나(이미 working 이면 바로) 기준 때보다 상태 번호(`stateSeq`, 없으면 시각)가 달라진 새 기록을 본 뒤에만 끝을 본다
  (같은 기록에서 done→idle 로 바뀐 것은 "사용자가 봄"이지 새 일이 아니다). 짧은 일이 관찰 사이에 끝났어도 새 번호의 끝 상태를 보면 끝으로 본다. 시작을 끝내 못 보면 유예(`wait` 3초, `ask` 8초) 뒤 지금 상태를 돌려준다.
  종료 코드 0 끝남 · 2 입력 대기 · 3 오류 · 124 시간 초과 · 1 기타(칸이 사라짐·꺼짐·상태를 알 수 없음·데몬을 오래 못 읽음). 여러 칸은 3 > 2 > 124 > 1 > 0 순. `--any` 는 먼저 끝난 칸이 나오면 돌아오고 나머지는 pending. 기본 제한 30분(`--timeout 0` 은 없음).
  0.4초마다 데몬 목록과 상태 기록 파일을 읽는다(앱의 2초 갱신과 무관). 목록을 못 읽은 회차(`observe()` 가 nil)는 건너뛰고(`ObservationGuard`) 연결이 닫혔거나 연속 30초 넘게 못 읽을 때만 `lost`(종료 코드 1)로 끝낸다 —
  칸이 닫힌 것(`gone`)과 다르다. 건너뛰는 동안에도 제한 시간은 흐른다.
- **ask**: 보내기 전에 거절할 것을 거른다 — 작업 중(지난 턴의 끝을 이번 답으로 착각), 입력 대기(글이 질문·권한 답이 됨, 종료 코드 2), 꺼짐, 상태 hook 없음. 그다음 대화 기록의 크기를 기준점으로 잡고 보내고 기다린 뒤
  기준점 **뒤에** 덧붙은 부분에서 마지막 답을 읽는다(`TurnReply`): claude 는 세션 기록 jsonl 에서 같은 `message.id` 의 글 조각을 이어 붙이고 도구 사이의 글("확인해 보겠습니다")은 마지막 답으로 치지 않으며,
  이번 턴에 글이 없으면 지난 답을 돌려주지 않는다. codex 는 rollout 의 마지막 assistant 메시지(없으면 SQLite 의 agentMessage 전체 — 보내기 전의 `rollout_ordinal` 기준점(`lastItemOrdinal`)보다 **뒤의** 것만, 기준점을 못 잡았으면 쓰지 않음),
  그것도 없으면 보내기 전보다 늘어난 화면 줄(stderr 에 알림, `--json` 은 `source: screen`).
  `--json` 은 `reply`·`source`(transcript|screen)·`state`·`exitCode`.
- **send**: 입력 대기(waiting — 권한 요청·질문)인 칸에는 거절(종료 코드 2, 이유 출력, `SendGuard`) — 글과 Enter 가 사람 대신 "Yes" 를 고르거나 질문의 답이 되기 때문이다. `--force` 일 때만 보낸다(꺼진 칸은 `--force` 로도 안 됨).
- **send 인코딩**(`PasteEncoding`): 셸 칸의 한 줄 짧은 글은 그대로, claude·codex 칸은 한 줄도 붙여넣기(입력창이 `!`·`/` 로 시작하는 글을 모드·명령으로 해석하지 않게), 여러 줄·400바이트 초과는 모든 칸에서 bracketed paste(`ESC[200~ … ESC[201~`) — 그 칸이 붙여넣기 모드(?2004)를 켰을 때만(데몬 replay 를 `TerminalModeTracker` 에 먹여 확인),
  꺼져 있으면 줄바꿈을 CR 로 바꿔 보낸다. 글 안의 ESC·제어 문자는 뺀다(붙여넣기 끝 표시를 글에 심어 빠져나오는 것을 막음). Enter 는 글과 **따로** 조금 뒤에(0.15~0.3초) 보낸다 — 같은 덩어리면 입력창이 줄바꿈 글자로 받아 제출되지 않는 일이 있다.
- **read**(`ScreenText`): 데몬 replay 를 화면 격자에 그려 읽는다(커서 이동·줄 지우기·스크롤 영역·대체 화면·넓은 글자). 색 코드만 지우면 claude 처럼 줄을 지우고 다시 그리는 화면이 겹쳐 나온다.
  앱의 터미널 엔진(SwiftTerm)을 쓰지 않은 것은 AppKit 을 끌고 와 hook 마다 뜨는 데몬 실행 파일이 무거워지기 때문이다.
- **new**: 칸을 데몬에 직접 만들고(`CreateRequest` — 앱의 "+ claude" 와 같은 방식: 셸에 `claude <설정 창의 새 세션 기본 옵션(launch.json)>` 을 넣는다, 이름은 `--name`) ID 를 출력한다. 폴더는 `--cwd`(상대 경로는 명령의 현재 폴더 기준으로 절대 경로로) → `--of` 칸의 폴더 → 부른 칸의 폴더 → 명령의 현재 폴더.
  (소켓 경로가 길어 `UnixSocket.connect` 가 term 폴더로 chdir 하면 "현재 폴더" 가 데몬 폴더가 되던 문제 — `DaemonLink` 가 연결 뒤 되돌린다.)
  처음 지시는 에이전트가 **자기 기록을 남긴 것을 본 뒤에만** 보낸다(`AgentReadiness`): claude 는 SessionStart hook 으로 세션이 짝지어진 뒤(폴더 신뢰 확인 창을 지나야 시작되므로 그 창에 Enter 를 보내 자동 승인하지 않음) 출력이 0.8초 잠잠할 때,
  codex 는 codex 세션 기록(스레드)이 생긴 뒤 1.2초 잠잠할 때. 45초 안에 확인하지 못하거나 claude 의 hook 이 설정에 없으면 **보내지 않고** "처음 지시를 보내지 못함: claude 가 확인을 기다리는 중일 수 있음, agentdeck read <ID> 로 확인" 을 stderr 로 내며 종료 코드 2 로 끝난다(칸은 남아 있고 ID 는 이미 출력됨).
- **앱 요청(배치·focus)**: 데이터 폴더 `term/requests/<ID>.json` 에 한 건씩 두는 **요청 파일**(`AppRequestQueue`)이고 앱이 폴더를 감시한다(`TermModel.watchRequests` — 쓰이면 바로 목록을 다시 받음, 2초 갱신에도 확인).
  분산 알림 대신 파일을 고른 까닭: 앱이 꺼져 있으면 알림은 사라지지만 파일은 남아 앱이 켜질 때 처리되고(60초 지난 것은 버림), 폴더가 사용자 전용(0700)이라 다른 사용자가 보낼 수 없으며,
  같은 사용자의 아무 프로세스나 흉내 낼 수 있고 순서·전달이 보장되지 않는 알림보다 단순·확실하다. 네트워크 포트는 없다. 앱이 없으면 요청은 무시돼도(`new`) 칸은 데몬에 있고 앱이 켜질 때 새 탭으로 붙는다.
  `new` 는 칸 ID 를 미리 정하므로 place 요청을 칸 만들기보다 **먼저** 남긴다(만들기에 실패하면 거둠) — 앱은 칸이 목록에 나타난 뒤에야 요청을 처리하므로 칸을 처음 보는 목록에서 바로 제자리에 붙이고 새 탭에 붙었다 옮겨지는 깜빡임이 없다.
  요청 id 는 UUID 형식이어야 하고 파일 이름과 같아야 한다(아니면 그 파일만 지우고 무시), 지울 때는 읽은 파일의 URL 로 지우며(`AppRequestQueue.Pending`), 지우기가 실패해도 같은 요청을 두 번 적용하지 않는다(`AppRequestApplier`).
  처리(`TermModel.applyRequests` → SessionCore `AppRequestApplier`, `show` 에서 `reconcile` 앞): place — 새 칸이 데몬 목록에 나타났으면 `Workspace.place`(`TermLayout/PanePlacement.swift`)로 부른 칸이 있는 탭에 붙인다.
  `--right`(기본)은 기준 칸 오른쪽, 이미 오른쪽 줄(앞서 만든 칸·하위 에이전트 칸)이 있으면 그 줄 맨 아래에 쌓고 줄을 같은 높이로 맞춘다(기준 칸 | (첫째 / 둘째 / …) — 둘째가 기준 칸과 첫째 사이에 끼지 않는다). `--down` 은 같은 원리를 가로·세로 바꿔
  아래 줄 맨 오른쪽에 쌓는다(기준 칸 / (첫째 | 둘째 | …), 같은 너비). 줄은 기준 칸과 맞닿은 칸만 센다. 입력 포커스와 보고 있는 탭은 바꾸지 않는다.
  앱이 먼저 새 탭으로 붙였으면 거기서 옮긴다. 이름은 직접 바꾼 이름이 되고(claude 는 `--name` 도 붙여 대화 이름으로 남는다), `--name` 없이 앱이 꺼져 있으면 데몬 칸 제목을 이름으로 쓴다. focus — 그 칸의 탭으로 가고 앱을 앞으로 가져온다.
- **close**: working·waiting 이면 `--force` 없이는 거절(종료 코드 1, 이유), 자기 칸도 `--force` 없이는 닫지 않는다. 꺼진 칸은 앱에서 닫는다(데몬에 없음).
- **스킬·링크 연결**(`OrchestrationConnection`, 설정 → 연결 "에이전트끼리 일 시키기"): 스킬은 `SkillInstaller`(abx 스킬과 같은 표식·덮지 않는 규칙)로 `~/.claude/skills/agentdeck-orchestrate` 에, 앱이 넣은 것이 앱의 것과 다르면 설정 창을 열 때 맞춘다.
  Codex 에는 넣지 않는다(claude 지휘용). 링크는 위 `CliLinkInstaller`.
- **한계**: 새 칸의 처음 지시(claude)·`ask` 는 에이전트 hook 이 연결돼 있어야 한다(없으면 처음 지시는 보내지 않고, `ask` 는 `unknown` 이라 거절). 화면 읽기는 데몬이 보관한 마지막 2MB 에서 격자를 다시 그리므로 아주 오래된 줄은 없다.
  `wait` 는 Esc 로 중단돼 `Stop` 이 안 온 칸을 "작업 중"으로 보고(앞의 "알려진 한계") idle_prompt 가 올 때까지 기다린다. 이미 떠 있는 칸과 예전 데몬이 만든 칸은 `agentdeck` PATH 가 없다(새로 띄우거나 링크 사용, 예전 데몬은 앱이 재시작을 안내).
- **시험**: `swift test --filter AgentCliTests`(칸 지정·대기 상태 기계·관찰 실패 처리·send 거절·처음 지시 확인·붙여넣기·마지막 답·표/JSON·화면 읽기·요청 파일·요청 적용·`PaneStateReader` 가 예전 `makeRows` 와 같은 상태), `CodexTests`(SQLite 기준점), `PanePlacementTests`, `CliBindingTests`, `CliLinkInstallerTests`.
  격리 데몬: `AGENTDECK_HOME=<임시> .build/debug/AgentDeckDaemon`(백그라운드) → 같은 환경 변수로 `AgentDeckDaemon cli new --shell`·`send`·`read`·`wait`·`ask`·`close` → 끝나면 `term/daemon.pid` 의 PID 만 `kill`.
  claude 상태는 `sessions/<세션>.json` 에 `pane`·`pid`(그 칸 셸의 PID 와 정확한 시작 시각)·`state`·`stateSeq` 를 직접 써서 흉내 낼 수 있다(칸의 셸이 "가짜 에이전트" 스크립트로 상태·대화 기록을 바꿈).

## 메뉴 막대

- 순서: AgentDeck · 파일 · 편집 · **보기** · 셸 · 이동 · **윈도우** · **도움말**(`main.swift` `buildMenu`). macOS 표준 틀을 따른다.
  - 앱 메뉴: 설정 아래 앱 항목들 뒤에 **서비스**(`NSApp.servicesMenu`, 시스템이 채움). "AgentDeck 종료"는 제목 그대로고 "앱을 꺼도 세션은 계속 실행됩니다"는 항목 풍선 도움말.
  - 윈도우(`NSApp.windowsMenu`): 최소화 ⌘M · 확대/축소 · 모두 앞으로 가져오기, 아래에 열린 창 목록(시스템). 작은 창(FloatPanel)은 창이 아니라 뷰라 목록에 없다. ⌘M 은 다른 단축키와 겹치지 않는다(`shortcuts` 에 없음).
  - 도움말(`NSApp.helpMenu`): "AgentDeck 도움말" 하나 → 릴리스 확인과 같은 저장소의 README(`UpdateCheck.repository`). 메뉴 검색 칸은 시스템이 붙인다.
- 보기 메뉴의 켜고 끄는 항목은 **지금 상태를 제목에 쓴다**(`AppDelegate.refreshStateLabels`, `validateMenuItem` 에서): "files 보기" ↔ "files 가리기", spaces 도 같고,
  "작은 터미널 보기/가리기", "세션 크게 보기" ↔ "세션 크기 되돌리기", 브라우저는 "브라우저 보기" ↔ "브라우저 가리기"(`tool-toggle:browser`) — 보이기/숨기기 쌍은 macOS 한국어 관례(시스템 메뉴의 "가리기"·"모두 보기")인
  **보기 / 가리기** 로 쓴다(메뉴·오른쪽 클릭 메뉴·풍선 도움말 모두). 셸 메뉴 "브라우저 열기"(⇧⌘B)는 다른 동작이라(그 세션이 보도록 정한 곳 — 작은 창·세션 창 안·별도 창 — 에 연다) 이름을 달리한다. 보기 메뉴의 "browser 위치" 하위 메뉴는 없앴다(작은 창 켜기·끄기 = 위 항목, 시험 명령 `dock browser float|hidden` 은 그대로).
  files·spaces "위치" 하위 메뉴(왼쪽·오른쪽·가리기)는 지금 자리에 진짜 ✓(`state`)를 단다.
- 오른쪽 클릭 메뉴(사이드바 머리 줄 `SidebarView`, 도구 버튼·머리 줄 `ToolWindows.menu(for:)`)는 제목에 ✓ 글자나 단축키 글자를 넣지 않는다 — "왼쪽에 두기"·"오른쪽에 두기"는 SwiftUI `Toggle`/`NSMenuItem.state` 로 진짜 ✓.
- 기기 메뉴(`DeviceMenu`)는 면책 줄 대신 머리 줄 기기 버튼 풍선 도움말과 "직접 크기 입력" 창에 같은 말을 둔다. 이름에 크기가 든 기기("Laptop 1280×800")는 크기를 한 번만 적고, 이름 속 `1280x800` 의 x 도 ×로 맞춘다.
  "최근"은 macOS 14 이상에서 시스템 구역 머리(`NSMenuItem.sectionHeader`), 13 은 꺼진 작은 글 줄.
- 별도 창 "⋯" 메뉴(`BrowserWindows.menu(for:)`): "다른 창 위에" 머리(14+ 구역 머리) 아래 일반 창·AgentDeck 쓸 때만 위·항상 위. "고른 방식은 새 세션의 기본값도 됩니다"는 항목 풍선 도움말.

## 사이드바 상태 줄(StatusFooterView)

평소(데몬이 붙어 있고 세션 유지가 온전함)에는 **사용량 두 줄(Claude ✻·Codex ‹›, 범례) + 한 줄("v0.4.1" ··· 설정)** 만 보인다. 앱·데몬 메모리, 빌드 번호,
"앱을 꺼도 세션은 계속 실행됩니다"는 버전 글자의 풍선 도움말로 옮겼다(데몬이 멀쩡할 때만 그 문장을 넣는다 — 이상하면 알림 줄이 말한다).
이상할 때만 줄이 늘고, 모두 맨 위에 모인다: 새 버전(중립 알약) → 이전 데몬·데이터 옮기기 실패 → 오류(`statusAttention` 글) →
데몬 연결 알림(`DaemonNotice`: 붙는 중 중립 점·연결 실패 `statusAttention` 점·세션 유지 제한 `warning` 점, 각각 풍선 도움말에 자세한 내용) → 사용량.
사용량은 70% 이상 호박, 90% 이상 빨강(`UsageTier`), 정보 없음·오래됨은 그대로 보인다. 새 버전 줄·설정 단추·위험 옵션 경고는 그대로.

## 작업 상태 표시와 알림

claude 화면마다 지금 무엇을 하는지를 왼쪽 목록(점 + "입력 대기 · 권한 요청" 같은 글), 묶음 점(안의 가장 급한 상태),
탭 제목 앞 점(탭 안 화면 중 가장 급한 상태), 분할 테두리 제목 앞("입력 대기 · <이름>")에 보인다. 색만으로 구분하지 않게 글·모양도 다르다.
왼쪽 목록 세션 줄은 점 뒤에 세션 종류 아이콘(✻ claude 주황 · ‹› codex 청록 · ›_ 셸 회색, `SessionKind` — 탭 제목·세션 전환·설정 구역 머리도 같은 것을 쓰고, ✻ 는 SF Symbol 이 없어 선 8갈래로 직접 그린다 `ClaudeMark`)이 이름 칸 왼쪽에 걸려 있고, 둘째 줄의 프로그램 단어도 같은 색이다(푸터 사용량 이름표도 같은 아이콘·색). 사용량 막대는 중립, 70% 이상 호박색, 90% 이상 빨강(`UsageTier` — 한 곳에서 정한다).
**상태가 없으면 점이 없다**(셸·연결 전 claude/codex·꺼진 화면): 사이드바·탭·세션 전환·묶음 머리 모두 아무것도 그리지 않고(`WorkStatus.dotShape` nil), 사이드바는 점 칸(8pt)만 남겨 이름이 어긋나지 않게 한다. 꺼진 화면은 둘째 줄이 "꺼짐 · …"이고 이름이 보조 글자색이다.
둘째 줄은 색 둘까지: 상태 말은 사람이 봐야 하는 상태(입력 대기·오류·완료)만 그 색(`WorkStatus.wordColor`)이고 굵지 않으며, 프로그램 단어는 종류 색, 나머지·구분점(`·` 하나, 같은 간격)은 보조 글자색 — 사이드바와 세션 전환이 같은 규칙. 점은 어디서나 8pt.
빨강("!" 오류 점 포함)은 "내 조작 필요"에만 쓴다(찾기 막대의 "0/0"도 보조 글자색). 오류 "!" 는 겹침 방식 없이 짝수-홀수 채우기로 구멍을 낸 한 모양이라 세션 전환을 띄워도 같다.

| 상태 | 색·모양 | 언제 (Claude Code hook) |
|---|---|---|
| 작업 중 | 주 글자색 찬 점, 천천히 숨 쉼(`WorkingPulse`) | `UserPromptSubmit`(질문을 보냄) |
| 입력 대기 | 빨강 테두리 점 ◉(탭 모양은 그대로 — 점만 다르다) | `PermissionRequest`(권한 요청), `Notification` 의 `permission_prompt`·`elicitation_dialog`·`elicitation_url_dialog`·`agent_needs_input` |
| 완료 | 세이지 초록 찬 점 | `Stop`(응답을 마침). 그 화면을 보면(앱이 앞에 있을 때) "쉬는 중"으로 바뀐다 |
| 오케스트레이션 중 | 점선 고리 + 가운데 숨 쉬는 점(작업 중과 같은 주 글자색 — 아직 일하는 중이다), "에이전트 N · 백그라운드 M" | `Stop` 의 `background_tasks` 에 아직 도는 일이 있음(아래). 알림·Dock 배지 없음 |
| 오류 | 빨강 찬 점에 "!" 를 뚫은 모양 | `StopFailure`(API 오류 등, 오류 종류를 함께 보임) |
| 쉬는 중 | 회색 속 빈 고리 | 완료를 확인했거나 `Notification` 의 `idle_prompt`(입력 없이 약 60초) |

- 같은 claude 프로세스가 열린 채로 다시 보낸 `SessionStart`(대화 압축 `source: compact` — 자동 압축은 응답 도중에 온다, 설정을 다시 읽으며 다시 온 `resume` 등)는 이어서 일하는 것이라 작업 상태를 그대로 둔다. 새 프로세스(`claude --resume`)나 `SessionEnd` 뒤에 돌아온 세션(`/resume`)은 "쉬는 중"부터.

- hook 은 세션 기록 파일(`sessions/<세션>.json`)에 `state`·`stateAt`·`stateMessage`·`pane`·`stateSeq`(상태를 적을 때마다 오르는 번호 — 같은 초 안의 변화도 구분해 알림이 빠지지 않게. 날짜 형식은 예전 빌드와 같다)를 적고, 앱은 2초마다 목록을 다시 만들며 읽는다.
  화면 짝짓기는 hook 이 적은 화면 ID(`pane`)가 먼저다.
- 알림: 입력 대기·완료·오류로 바뀌면 macOS 알림을 보낸다(누르면 그 화면으로). 지금 보고 있는 화면, 앱을 켠 직후 이미 그 상태였던 화면은 알리지 않는다.
  Dock 아이콘 배지에 확인이 필요한 화면 수가 뜬다. `AGENTDECK_NO_NOTIFY=1` 이면 알림을 보내지 않는다(시험용). 묶음 ID 가 바뀌어(0.4) 알림 권한은 다시 묻는다.
- 오케스트레이션 중(메인은 응답을 마쳤는데 맡긴 백그라운드 일이 도는 동안). 실측 Claude Code 2.1.303:
  - **hook**: `Stop` 입력에 `background_tasks`(그때 도는 일 — 상태 running·pending 만, 항목 `id`·`type`(`subagent`·`shell`·`monitor`·`workflow`·
    `teammate`·`cloud session`·`MCP task`·`dream`…)·`status`·`description`)가 온다(바이너리의 Stop 입력 만들기에서 `taskRegistry` 를 직렬화하는 것 확인,
    공식 문서 hooks "Stop input"). hook 이 이 목록을 기록(`background`)에 남긴다. `dream`·`auto-mode scan`·`memory import` 는 내부 정리라 뺀다.
    **아티팩트 연결(monitor_ws)도 뺀다**: 세션이 아티팩트를 게시하면 Claude Code 가 그 댓글 감시·실시간 화면 연결을 세션 끝까지 열어 두고
    Stop 목록에 `{"type":"monitor"}`(`command`·`server`·`tool` 없음, ID 는 `s` + 8자)로 넣는다. 맡긴 일이 아니고(Claude Code 의 백그라운드 대기
    판단에도 들지 않는다) 끝났다는 파일도 남기지 않아, 세면 일이 다 끝나도 "오케스트레이션 중"이 남았다(2026-10-28 사용자 세션 4개).
    새 hook 은 지켜보는 대상이 없는 monitor 를 목록에 넣지 않고, 이미 저장된 기록은 ID 규칙(`s` + 8자 monitor)으로 세지 않는다.
    에이전트 = subagent·teammate·workflow·cloud session, 백그라운드 = 셸·모니터·MCP 작업(모르는 종류 포함). 필드가 없는 예전 판은 예전 그대로(완료).
  - **끝남 확인(파일)**: 앱이 2초 목록 갱신 때, Stop 목록이 남은(완료·쉬는 중·입력 대기) 세션만 일마다 stat·작은 읽기 한두 번(새 타이머 없음).
    - 하위 에이전트: `~/.claude/projects/<폴더>/<세션>/subagents/agent-<id>.meta.json` 의 `"finished":true`(끝날 때 meta 를 고쳐 쓴다.
      SendMessage 로 다시 이어 시키면 finished 가 빠진 meta 로 다시 쓰는 것을 확인). meta 에 없으면(10/16 이전 판) 기록 끝에서 마지막
      `"type":"assistant"` 줄이 `"stop_reason":"end_turn"` 이고 그 뒤에 user 줄이 없으면 끝(실제 기록 20개 모두 meta 와 일치, 도는 에이전트는 tool_use).
    - 셸: `/private/tmp/claude-<uid>/<폴더>/<세션>/tasks/<id>.output`(에이전트는 그 기록으로 가는 링크, 셸은 일반 파일) 끝 줄이
      `[exited with code N]`·`[killed]` 면 끝(실측 — 끝난 것은 모두 표시가 있고, 표시 없는 파일은 `sleep` 이 실제로 열고 있었다).
      출력 파일이 없어졌으면(폴더는 있음) 끝, 폴더를 못 찾거나(`CLAUDE_CODE_TMPDIR` 를 바꾼 경우) 파일이 없는 종류(워크플로 등)는 hook 을 믿는다.
      시험용으로 `AGENTDECK_CLAUDE_TMP` 로 바꾼다.
  - **상태 규칙**(`WorkStateRules.effective`): 완료·쉬는 중 + 도는 일 있음 → 오케스트레이션 중(확인한 완료여도). 다 끝난 직후 60초(`reportGrace`)도
    오케스트레이션 중 — 백그라운드 에이전트가 결과를 보고하면 Claude Code 가 메인 턴을 스스로 시작하고 이때도 `UserPromptSubmit` 가 온다
    (문서: "A background subagent reporting back") → 작업 중 → 남은 일 없는 `Stop` → 완료(알림 한 번). 60초 안에 hook 이 안 오면
    원래 완료로 돌아가 그때 알린다(같은 상태 번호라 한 번만). 하위 에이전트의 권한 요청은 지금처럼 입력 대기(알림)이고, 허락해 그 에이전트 기록이
    늘면(메인 대화는 그대로) 오케스트레이션 중으로 돌아간다.
  - `SubagentStart`·`SubagentStop` hook 도 있지만(입력에 `agent_id`·`agent_type`·`agent_transcript_path`, SubagentStop 도 `background_tasks`)
    넣지 않았다: 백그라운드 일이 끝나면 위 보고 턴의 `UserPromptSubmit`→`Stop` 이 새 목록을 주므로 더 얻는 것이 없고, 넣으면 모든 사용자에게
    "갱신하기" 안내가 다시 뜬다. hook 을 놓쳐도 파일 확인과 60초 대비책이 받친다.
  - 하위 에이전트 줄의 "작업 중"도 같은 끝 표시로 정한다(예전: 최근 1분 안에 기록이 늘었는지 — 긴 명령을 기다리면 끝난 것처럼 보였다).
    끝 표시가 없어도 12분 넘게 기록이 그대로면 멈춘 것으로 본다.
  - Codex: 부모 턴이 끝났는데(완료·쉬는 중) 하위 에이전트(`thread_spawn_edges` 가 닫히지 않았고 그 턴이 진행 중)가 있으면 오케스트레이션 중
    (하위 훑기 10초 주기 결과). `CodexChildRules.activity` 는 작업 중인 자식을 `stateAt` 이 오래됐다는 이유로 제외하지 않는다.
    끝난·닫힌·쉬는 자식은 상태 시각에서 15분 뒤 제외한다. 방치된 기록은 rollout 수정 시각(이미 stat 한 값)과 상태 시각이 모두 24시간 넘게 그대로면 제외한다.
    SQLite 에서 턴을 읽었다면 `thread_history_1.sqlite`·WAL 수정 시각도 함께 본다(rollout 을 더 쓰지 않는 새 CLI 대응).
    공용 DB 에 다른 세션이 쓰면 제외가 늦어질 수 있고, 파일 시각을 모르면 작업 중인 자식을 유지한다. Codex 의 백그라운드 셸은 알아낼 방법이 없어 보지 않는다.
- **기존 사용자는 사이드바 맨 위 알림의 "갱신하기"를 한 번 눌러야 한다.** 예전 연결(SessionStart·SessionEnd 만)으로는 상태 hook 이 없어
  claude 화면이 상태 없이 claude 색 점으로만 보인다. 갱신은 그 뒤 새로 시작하는(또는 다시 연) claude 세션부터 적용된다.
- 알려진 한계:
  - Esc 로 중단하면 `Stop` 이 오지 않아 "작업 중"으로 남는다. 약 60초 뒤 `idle_prompt` 가 와서 "쉬는 중"으로 바로잡힌다.
  - 권한 요청 `Notification` 은 늦게 올 수 있어 `PermissionRequest` 로 바로 "입력 대기"로 바꾼다. 허락한 뒤에는 따로 오는 hook 이 없어,
    "입력 대기" 시각보다 2초 넘게 뒤에 대화 파일이 늘면 다시 일하는 것으로 보고 "작업 중"으로 바꾼다(추정).
  - "완료 → 쉬는 중"은 앱이 앞에 있고 그 화면을 고르고 있을 때만 바뀐다.
  - 끝나지 않는 백그라운드 셸(개발 서버·`tail -f`·사람이 띄운 모니터)을 띄운 세션은 그것이 도는 동안 계속 오케스트레이션 중이고 완료로 알리지 않는다
    (Claude Code 도 "백그라운드 일이 깨워 줄 때를 기다리는 중"으로 본다).

아직 없는 것: 글꼴·색 설정.
