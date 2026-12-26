# [ATT] 실기기에서 방송 음성 꺼내기, 인식, 번역 확인

## 1. 목표
iOS에서 외부 프로그램 없이 실시간 방송에 한국어 자막을 띄울 수 있는지 실제 iPhone과 iPad에서 확인한다. 아래 세 가지가 이어져서 동작하고, 번역까지 끝난 자막이 재생보다 먼저 준비되는지를 숫자로 남긴다.
1. `AVPlayerItemSampleBufferOutput`으로 HLS 음성을 재생보다 앞서 꺼내기
2. Apple 음성 인식(`SpeechAnalyzer`, `SpeechTranscriber`)
3. Apple 번역(`TranslationSession`)으로 한국어로 옮기기

- 버전: 0.0.0 -> 0.1.0
- 시험 기기: iPhone 16 (iPhone17,3), 11형 iPad Pro 3세대 (iPad13,4). 둘 다 iOS/iPadOS 27.3.1
- 시험 언어: 영어, 일본어, 스페인어, 독일어 (번역), 한국어 (받아쓰기만)
- 범위 밖: 채널 목록과 즐겨찾기, 다시 연결, 백그라운드 재생, PiP, 자막 모양 다듬기, 앱 아이콘, 언어 자동 감지, `SpeechTranscriber`가 지원하지 않는 언어(러시아어, 아랍어 등), ffmpeg를 쓰는 대안

### 확인한 전제 (2026-12-26, M1 Max, macOS 27.3, Xcode 27.2)
| 전제 | 결과 |
| :--- | :--- |
| HLS 음성을 꺼낼 수 있나 | Mac에서는 된다. 실제 방송 9개를 25초씩 받아 모두 음성이 나왔다. 정상 재생된 채널은 대체로 재생보다 4~38초 앞섰다. 스페인 채널 2개는 시작이 늦었고 하나는 25초 안에 재생되지 않았다 |
| iOS에서도 되나 | **모른다. 이 계획이 답할 것.** Apple 포럼 841350번 글(2026-08)에 iOS 27에서 음성이 오지 않는다는 보고가 있고, Apple이 자료를 요청한 뒤 해결책이 없다. 그 코드는 `readyToPlay` 뒤에 출력을 붙였다. Mac 시험은 재생 전에 붙였다 |
| 인식기에 바로 넣을 수 있나 | 된다. `requestedAudioFormat`에 `bestAvailableAudioFormat`의 값(16kHz, 1채널, Int16)을 주면 같은 형식으로 나와 변환이 필요 없었다 |
| 자막 시각 | `AnalyzerInput(buffer:bufferStartTime:)`에 음성의 PTS를 주면 결과의 시각이 재생 시각과 같은 축이 된다. `audioTimeRange`로 단어마다 시작과 끝이 나온다 |
| 자막이 앞서나 (한국어) | 바로 재생하면 EBS, KTV에서 앞선 폭이 -0.2~26초로 들쭉날쭉했다. 15초 멈췄다가 재생하면 멈춘 동안에도 음성이 쌓여 약 18~28초 앞섰다 |
| 결과의 길이 | 한 번에 5~21초 분량이 여러 문장으로 온다. 그대로는 자막으로 길어서 나눠야 한다 |
| `.fastResults` 옵션 | 한국어 방송 2개에서 뚜렷한 차이가 없었다. 쓰지 않는다 |
| 언어 지원 (Mac에서 조회) | `SpeechTranscriber` 45개 지역(영어, 일본어, 스페인어, 독일어, 한국어 포함). 시험 언어 모두 한국어 번역을 지원한다. iOS 목록은 다를 수 있다 |
| 번역 | Mac에 받은 번역 언어가 없어 실행해 보지 않았다 |
| 컴파일 | Mac 시험 코드가 iOS 27 SDK에서 그대로 타입 검사를 통과했다 |
| 접근 제한 | 춘천MBC는 403이었다. 목록에 추가 헤더가 있는 채널은 시험에서 뺀다 |

## 2. 전체 흐름
```
방송 주소 -> AVPlayerItem -+-> AVPlayer (N초 멈췄다가 재생) -----------> 화면
                          |                                              ^
                          +-> SampleBufferOutput -> SpeechAnalyzer       | 재생 시각에 맞춰 표시
                                                      -> 문장으로 나누기  |
                                                      -> 번역 (한국어면 생략) -> 자막
```

## 3. 단계별 상세
### 1) 모델 준비
- `SpeechTranscriber.isAvailable`과 `supportedLocale(equivalentTo:)`를 확인한다. 안 되면 이유를 화면과 기록에 남기고 멈춘다.
- 인식 모델: `AssetInventory.assetInstallationRequest(supporting:)`이 값을 주면 `downloadAndInstall()`로 받는다. 상태 값이 `supported`여도 동작한 적이 있으므로 상태만 보고 막지 않는다.
- 번역 모델: SwiftUI `.translationTask(source:target:)`가 준 세션에서 `prepareTranslation()`을 부른다. 처음 쓰는 언어는 시스템이 받기 확인 창을 띄우므로 **사용자가 기기에서 한 번 눌러야 한다**. 번역은 이 세션으로 계속한다.
- 준비에 걸린 시간을 기록한다. 준비가 끝난 뒤에 방송을 연다.

### 2) 음성 꺼내기
- `AVAudioSession`을 `.playback`으로 켠다.
- `AVPlayerItem`을 만든 직후, 플레이어에 넣기 전에 출력을 붙인다. `preferredForwardBufferDuration = 30`.
- `nextSampleBuffer()`를 반복해 읽는다. 샘플이 0개인 버퍼는 건너뛴다. 형식이 인식기와 다르면 `AVAudioConverter`로 바꾼다.
- `sequenceWasRestarted`가 오면 기록한다. 시각이 뒤로 가면 인식기가 거부할 수 있으므로, 이미 보낸 시각보다 앞선 버퍼는 버리고 개수를 센다.
- 20초 안에 음성이 하나도 없으면 "음성 없음"으로 기록하고, `readyToPlay` 뒤에 출력을 다시 붙여 한 번 더 시험한다. 그래도 없으면 실패로 끝낸다.

### 3) 인식과 문장 나누기
- `reportingOptions: []`, `attributeOptions: [.audioTimeRange]`.
- 확정된 결과를 문장 끝 부호(`. ? ! 。 ？ ！`)에서 나눈다. 시각은 첫 단어의 시작과 마지막 단어의 끝이다. (변경: 8초를 넘는 문장은 번역한 뒤에 번역문을 나눈다)

### 4) 번역
- 방송의 자막 트랙 자동 선택을 끄고(변경) `.lowLatency` 방식으로(변경) 문장마다 `translate(_:)`를 순서대로 부른다. 실패하면 원문을 자막으로 쓰고 실패 수를 센다. 한국어 방송은 건너뛴다.

### 5) 재생과 표시
- 첫 음성이 오고 N초(기본 15) 뒤에 재생한다. 재생 시각에 맞는 자막을 영상 아래에 보여준다.

- 재생이 8초 안으로 따라오면 `finalize(through:)`로 확정을 재촉한다. (구현 중 추가, 이유는 구현 노트)

### 6) 측정
시작한 뒤 자막마다 한 줄, 10초마다 요약 한 줄을 화면과 표준 출력에 남긴다.

| 값 | 뜻 |
| :--- | :--- |
| 첫 음성 | 방송을 연 뒤 첫 버퍼까지 걸린 시간 |
| 앞선 음성 | 꺼낸 음성의 끝 - 재생 시각 |
| 여유 | 자막 시작 시각 - 번역까지 끝났을 때의 재생 시각. 재생 전이면 재생할 때까지 남은 시간을 더한다. 0보다 크면 제때 나온 것이다. 긴 문장은 나눈 자막마다 센다 |
| 제때 비율 | 여유가 0 이상인 자막 / 전체 자막. 말이 이미 나왔는데 번역이 안 끝난 문장("밀림")도 전체에 넣는다 |
| 번역 시간 | 한 문장의 번역에 걸린 시간 (중앙값, 최댓값) |
| 상태 | 재생 멈춤 횟수, 되돌아간 횟수, 버린 버퍼, 메모리, 발열 상태(`thermalState`) |

## 4. 공통 모듈
- 앱 인수로 자동 시작: `-url <주소> -lang <ja-JP 등> -delay 15 -seconds 300`. `UserDefaults`가 인수를 읽으므로 따로 해석하지 않는다. 시간이 다 되면 요약을 출력하고 끝낸다.
- 화면에서도 주소, 언어를 넣고 시작할 수 있다.
- 주소는 `http`와 `https`만 받는다. 기록에는 주소를 남기지 않는다 (계정이 들어 있을 수 있다).

## 5. 구현 구조
| 파일 | 내용 |
| :--- | :--- |
| `MySplayer.xcodeproj/project.pbxproj` | `my_btpad`의 구성을 따른다 (objectVersion 77, 폴더 동기화). iOS 27.0 이상, iPhone과 iPad, 번들 ID `io.github.saibi.my-splayer-ios`, Swift 5 모드 |
| `Version.xcconfig` | `MARKETING_VERSION`과 `#include? "Local.xcconfig"` |
| `Local.xcconfig` | `DEVELOPMENT_TEAM`. git 제외. 없으면 이 Mac의 서명 인증서에서 팀 ID를 확인해 루트에 만들고 워크트리에 복사한다. 값은 화면이나 문서에 쓰지 않는다 |
| `MySplayer/Info.plist` | `NSAllowsArbitraryLoadsInMedia` (http 방송이 있다) |
| `MySplayer/App.swift` | 화면: 주소와 언어, 영상, 자막, 기록 |
| `MySplayer/Captioner.swift` | 음성 꺼내기, 인식, 번역, 측정 |
| `MySplayer/Cues.swift` | 문장 나누기, 시각으로 자막 찾기, 통계. Foundation만 쓰는 순수 함수 |
| `tests/test_cues.swift` | `Cues.swift`를 Mac에서 시험 |
| `run_device.sh` | 빌드, 설치, 인수를 넘겨 실행하고 기록을 받는다 (`devicectl device process launch --console --terminate-existing`). `my_btpad/reinstall_btpad.sh`를 참고 |

- 외부 의존성은 없다. 채널 주소는 저장소에 넣지 않고, 시험할 때 iptv-org 목록에서 고른다.
- my_splayer의 채널 목록 코드는 이번에 가져오지 않는다. 본 기능을 만들 때 복사한다.

## 6. 결정 사항
- **ATT-Q1** 시험 앱을 어떻게 둘까 - 본 앱의 첫 버전으로 / `spike/`에 따로 만들고 지움
  - [확정] 본 앱의 첫 버전으로 만든다. 프로젝트 이름과 번들 ID를 본 앱 것으로 하고, 통과하면 여기에 채널 목록과 화면을 붙인다. 음성 꺼내기, 인식, 번역 코드는 본 앱에도 그대로 필요하기 때문이다.

## 7. 마일스톤
| # | 내용 | 완료 기준 |
| :--- | :--- | :--- |
| ATT-M1 | 프로젝트와 `Cues.swift` | 로직 시험 통과, 서명 없는 기기용 빌드 성공 |
| ATT-M2 | 음성 꺼내기와 인식 | 두 기기에서 한국어 방송 1분의 자막이 나온다. 안 되면 오류, 시스템 로그, 시도한 방법을 구현 노트에 남기고 **멈춰서 사용자에게 알린다** |
| ATT-M3 | 번역과 표시 | 두 기기에서 일본어 방송의 한국어 자막이 말과 맞는 때에 보인다 |
| ATT-M4 | 측정 | 두 기기에서 5개 언어를 60~75초씩 (변경: 사용자 요청으로 5분에서 줄임) 돌려 6)의 표를 구현 노트에 남긴다. 판정: 제때 비율 95% 이상이고 자막 때문에 재생이 멈추지 않으면 [가능], 아니면 원인과 함께 [조건부] 또는 [불가] |
