# my_splayer_ios

세계 IPTV 생방송을 한국어 자막과 함께 보는 iOS/iPadOS 앱입니다. macOS 앱 [my_splayer](https://github.com/saibi/my_splayer)의 모바일 버전입니다.

아직 시험 단계입니다. 방송 주소와 언어를 직접 넣으면, 기기 안에서 음성을 인식하고 번역해 자막을 보여줍니다. 채널 목록은 아직 없습니다. iPhone 16과 iPad Pro 11형(M1)에서 영어, 일본어, 스페인어, 독일어, 한국어 방송으로 확인했습니다 ([결과](impl/ATT_impl_claude-opus-5-6.md)).

- iOS/iPadOS 27 이상이 필요합니다. 방송 음성을 꺼내는 API가 27에서 생겼습니다.
- 인식과 번역은 Apple의 기기 내장 기능으로 하고, 영상과 음성을 밖으로 보내지 않습니다. 처음 쓰는 언어는 모델을 받습니다.
- 자막을 먼저 준비하려고 재생을 15초 늦게 시작합니다.

## 개발
- clone한 뒤 한 번 실행: `git config core.hooksPath .githooks` (비밀 정보가 커밋되는 것을 막습니다)
- 실기기에서 실행: 루트에 `Local.xcconfig`를 만들어 `DEVELOPMENT_TEAM = <팀 ID>`를 적고 (git에 들어가지 않습니다) `sh run_device.sh <UDID>`
- 계획과 진행 상태: [plan/README.md](plan/README.md)
- 에이전트 작업 규칙: [AGENTS.md](AGENTS.md)

## 라이선스
[MIT 라이선스](LICENSE)입니다.
