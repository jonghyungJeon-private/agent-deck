#!/usr/bin/env bash
# AgentDeck.app 을 dist/ 에 만들고, 배포용 zip(dist/AgentDeck-<버전>.zip)도 만든다. Apple Silicon(arm64) 전용, ad-hoc 서명.
#   scripts/build-term-proto.sh                    # release
#   VERSION=0.3.0 scripts/build-term-proto.sh
#   CONFIG=debug scripts/build-term-proto.sh
# 동료 설치: scripts/install.sh dist/AgentDeck-<버전>.zip (릴리스에 올린 뒤에는 인자 없이 — README 참고)
# 실행 파일 AgentDeck·AgentDeckDaemon, 묶음 ID dev.agentdeck.app, 데이터 ~/Library/Application Support/AgentDeck
# (0.3 까지는 ClaudeTerm·ClaudeTermDaemon·dev.claude-sessions.term·ClaudeSessions — 앱이 예전 데몬·데이터를 이어받는다).
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
VERSION="${VERSION:-0.12.10}"
[[ "$(uname -m)" == arm64 ]] || { echo "Apple Silicon(arm64) 에서 빌드하세요" >&2; exit 1; }
BUNDLE_ID="${BUNDLE_ID:-dev.agentdeck.app}"
swift build -j 2 -c "$CONFIG" --product AgentDeckDaemon
swift build -j 2 -c "$CONFIG" --product AgentDeck
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP=dist/AgentDeck.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# 앱 강조색(AccentColor: 잉크 블루, 다크 #73a1dc / 라이트 #346aac) — 기본 강조색 "다중 색"일 때 스위치·선택·포커스 링 같은 기본 컨트롤이 쓴다.
# Resources/Assets.xcassets 를 actool 로 Assets.car 에 넣고 Info.plist 의 NSAccentColorName 으로 가리킨다. actool(Xcode)이 없으면 건너뛴다(시스템 강조색 그대로).
ACCENT_PLIST_KEY=""
if actool_out="$(xcrun --find actool 2>/dev/null)" && [[ -n "$actool_out" ]]; then
  xcrun actool Resources/Assets.xcassets --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 13.0 \
    --output-partial-info-plist /dev/null >/dev/null
  [[ -f "$APP/Contents/Resources/Assets.car" ]] || { echo "actool 이 Assets.car 를 만들지 못했습니다" >&2; exit 1; }
  ACCENT_PLIST_KEY='<key>NSAccentColorName</key><string>AccentColor</string>'
else
  echo "경고: actool(Xcode)이 없어 앱 강조색을 건너뜁니다" >&2
fi
cp "$BIN_DIR/AgentDeck" "$BIN_DIR/AgentDeckDaemon" "$APP/Contents/MacOS/"
# 예전 이름 → 새 데몬. 이미 떠 있던 claude 세션은 시작할 때 읽은 hook 명령(…/ClaudeTermDaemon hook)을 계속 쓰므로,
# 업데이트 뒤에도 그 세션들의 상태 기록이 끊기지 않게 둔다(새 hook 은 AgentDeckDaemon 을 가리킨다). 나중 판에서 뺀다.
ln -s AgentDeckDaemon "$APP/Contents/MacOS/ClaudeTermDaemon"
for bin in AgentDeck AgentDeckDaemon; do
  [[ "$(lipo -archs "$APP/Contents/MacOS/$bin")" == arm64 ]] || { echo "$bin 이 arm64 가 아닙니다" >&2; exit 1; }
done
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>ko</string>
	<key>CFBundleExecutable</key><string>AgentDeck</string>
	<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
	<key>CFBundleName</key><string>AgentDeck</string>
	<key>CFBundleDisplayName</key><string>AgentDeck</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$VERSION</string>
	<key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>NSHighResolutionCapable</key><true/>
	$ACCENT_PLIST_KEY
	<key>LSArchitecturePriority</key><array><string>arm64</string></array>
	<key>NSHumanReadableCopyright</key><string>사내 배포용</string>
</dict>
</plist>
PLIST
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# 글꼴(JetBrains Mono·D2Coding, OFL / Symbols Nerd Font, MIT) — 앱 안에서만 등록해 쓴다(Resources/Fonts/README.md)
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
# SwiftTerm 의 선택형 Metal renderer 가 읽는 셰이더.
cp -R "$BIN_DIR/SwiftTerm_SwiftTerm.bundle" "$APP/Contents/Resources/"
# Markdown 미리보기 변환기(marked, MIT) — 앱 안에서만 쓰고 실행 중에 네트워크에서 받지 않는다
mkdir -p "$APP/Contents/Resources/Markdown"
cp Resources/Markdown/marked.umd.js Resources/Markdown/LICENSE "$APP/Contents/Resources/Markdown/"
# Markdown 미리보기의 다이어그램(mermaid, MIT) — 보이지 않는 웹 화면에서 SVG 로 그린다(Resources/Mermaid/README.md)
mkdir -p "$APP/Contents/Resources/Mermaid"
cp Resources/Mermaid/mermaid.min.js Resources/Mermaid/LICENSE "$APP/Contents/Resources/Mermaid/"
# 브라우저(abx): 에이전트가 쓰는 abx 단일 실행 파일과 엔진은 Helpers, 에이전트 안내(SKILL.md)는 Resources/abx.
# ABX_DIST(agent-browser 의 scripts/build-single.sh 결과 폴더)가 없으면 ABX_SRC(기본: 이 저장소 옆의 agent-browser/packages/abx)에서 만든다.
# 둘 다 없으면 실패 — 개발 중 abx 없이 빌드하려면 ABX_SKIP=1.
if [[ "${ABX_SKIP:-0}" != 1 ]]; then
  ABX_SRC="${ABX_SRC:-$(cd "$(git rev-parse --git-common-dir)/../.." 2>/dev/null && pwd)/agent-browser/packages/abx}"
  if [[ -z "${ABX_DIST:-}" ]]; then
    [[ -x "$ABX_SRC/scripts/build-single.sh" ]] || { echo "abx 를 찾지 못했습니다: ABX_DIST·ABX_SRC 를 지정하거나 ABX_SKIP=1" >&2; exit 1; }
    ABX_DIST="$(swift build -c "$CONFIG" --show-bin-path)/abx-dist"
    "$ABX_SRC/scripts/build-single.sh" "$ABX_DIST" >/dev/null
  fi
  for f in abx agent-browser SKILL.md VERSION; do [[ -e "$ABX_DIST/$f" ]] || { echo "$ABX_DIST/$f 가 없습니다" >&2; exit 1; }; done
  mkdir -p "$APP/Contents/Helpers" "$APP/Contents/Resources/abx"
  cp "$ABX_DIST/abx" "$ABX_DIST/agent-browser" "$APP/Contents/Helpers/"
  # VERSION = 어떤 abx·엔진을 넣었는지(문제를 볼 때·릴리스 기록용)
  cp "$ABX_DIST/SKILL.md" "$ABX_DIST/VERSION" "$APP/Contents/Resources/abx/"
  for bin in abx agent-browser; do
    [[ "$(lipo -archs "$APP/Contents/Helpers/$bin")" == arm64 ]] || { echo "$bin 이 arm64 가 아닙니다" >&2; exit 1; }
  done
  # 안쪽 실행 파일부터 서명한다(앱 서명이 Helpers 를 봉인한다). hardened runtime 을 쓰지 않으므로 bun 의 JIT entitlement 는 필요 없다.
  codesign --force --sign - "$APP/Contents/Helpers/abx" "$APP/Contents/Helpers/agent-browser"
  "$APP/Contents/Helpers/abx" skill | cmp -s - "$APP/Contents/Resources/abx/SKILL.md" \
    || { echo "넣은 abx 가 Resources/abx/SKILL.md 를 읽지 못합니다" >&2; exit 1; }
fi
# agentdeck 명령(칸 사이 오케스트레이션): Helpers/agentdeck 는 같은 묶음의 AgentDeckDaemon 을 가리키는 상대 심볼릭 링크다 —
# 데몬 실행 파일이 이름이 agentdeck 로 불리면 `cli` 로 동작한다(main.swift). 데몬이 칸마다 PATH(term/bin 의 agentdeck → 이 링크)와
# AGENTDECK_PANE_ID 를 넣고, 설정 → 연결이 ~/.local/bin/agentdeck 링크를 걸 수 있다. 에이전트에게 쓰는 법을 가르치는 스킬은 Resources/agentdeck-orchestrate.
# 왜 셸 래퍼가 아닌가: Helpers 는 코드 위치라 서명 안 된 스크립트가 있으면 `codesign --verify --deep --strict` 가 실패하고,
# 스크립트 서명은 확장 속성에 들어가 배포 zip(ditto --noextattr)에서 사라진다. 링크는 서명할 것이 없고 앱 서명이 그대로 봉인한다.
# 서명 순서: 링크·스킬을 먼저 놓고, 실행 파일(AgentDeckDaemon)을 서명한 다음 맨 마지막에 앱을 서명한다.
mkdir -p "$APP/Contents/Helpers" "$APP/Contents/Resources/agentdeck-orchestrate"
ln -s ../MacOS/AgentDeckDaemon "$APP/Contents/Helpers/agentdeck"
cp Resources/agentdeck-orchestrate/SKILL.md "$APP/Contents/Resources/agentdeck-orchestrate/SKILL.md"
codesign --force --sign - "$APP/Contents/MacOS/AgentDeckDaemon"
codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
# 만든 앱 점검: 서명이 Helpers·Resources 까지 봉인했는지, Helpers/agentdeck 가 묶음 안의 데몬 cli 를 부르는지(데몬에는 붙지 않는 help)
codesign --verify --deep --strict "$APP"
CLI_HELP="$("$APP/Contents/Helpers/agentdeck" help)"
[[ "$CLI_HELP" == agentdeck* ]] || { echo "Helpers/agentdeck 가 cli 를 부르지 못합니다" >&2; exit 1; }
ZIP="dist/AgentDeck-$VERSION.zip"
rm -f "$ZIP"
# 확장 속성(._ 파일)은 빼고 묶는다 — 서명은 실행 파일·_CodeSignature 안에 있다
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"
echo "✔ $APP"
echo "✔ $ZIP"
