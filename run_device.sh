#!/bin/sh
# 실기기에 빌드, 설치, 실행하고 앱의 기록을 받는다. 기기는 연결하고 잠금을 풀어 둔다.
# 사용: sh run_device.sh <UDID> [앱 인수]
#   예: sh run_device.sh <UDID> -url https://... -captionsOn YES -lang ja-JP -seconds 60 -muted YES
# 앱 인수: -url(KBS의 API 주소도 됨) -referrer -agent -seconds(재생을 시작한 때부터) -captionsOn -lang -muted
#   -country -listURL -kbsURL(목록과 방송 주소를 묻는 곳. https://127.0.0.1:1/ 이면 받기 실패)
# UDID는 xcrun devicectl list devices로 확인한다. 서명 팀 ID는 Local.xcconfig에 둔다 (AGENTS.md).
set -eu
cd "$(dirname "$0")"
[ $# -ge 1 ] || { sed -n '2,7p' "$0" | cut -c3-; exit 1; }
device=$1
shift
[ -e Local.xcconfig ] || { echo "Local.xcconfig가 없습니다. DEVELOPMENT_TEAM = <팀 ID> 한 줄로 만드세요."; exit 1; }
mkdir -p build
log=build/run_device.log
xcodebuild -project MySplayer.xcodeproj -scheme MySplayer -configuration Debug -destination "id=$device" \
  -derivedDataPath build/dev -allowProvisioningUpdates build >"$log" 2>&1 || { grep -E 'error:|errSec' "$log" | sort -u | head -20; echo "빌드 실패 ($log)"; exit 1; }
xcrun devicectl device install app --device "$device" build/dev/Build/Products/Debug-iphoneos/MySplayer.app >"$log" 2>&1 ||
  { tail -20 "$log"; echo "설치 실패"; exit 1; }
exec xcrun devicectl device process launch --console --terminate-existing --device "$device" io.github.saibi.my-splayer-ios -- "$@"
