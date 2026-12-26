# [LAP] 목록 배치 바꾸기와 자막이 나오는 PiP

## 1. 목표
보면서 채널을 고르는 화면을 사용자가 정할 수 있게 하고, 앱을 나가도 작은 창(PiP)에서 자막과 함께 계속 보게 한다 (LAP = layout and PiP).
- 가로: iPhone에서도 채널 목록을 볼 수 있다. iPhone과 iPad 모두 버튼으로 목록을 보이고 감춘다. 전체 화면과는 다른 기능이다 (영상 아래 줄과 상태 막대는 남는다. iPhone에서 목록을 감추면 지금처럼 영상만 크게 나온다).
- 세로: 영상을 위나 아래로 끌어 목록과 자리를 바꾼다.
- PiP: 번역 자막이 나오는 작은 창. 홈으로 나가면 저절로 시작하고 버튼으로도 시작한다 (LAP-Q1). 창 크기는 iOS의 기본 손동작(펼치기, 오므리기)으로 바꾸고, 자막 글자는 창 크기에 맞춘다.
- 범위 밖: PiP 없이 소리만 나오는 백그라운드 재생, 앱이 PiP 창의 크기나 위치를 직접 정하기(API가 없다), 가로에서 목록을 오른쪽에 두기, 목록 폭 조절, 되감기
- 버전: 0.2.0 -> 0.3.0

### 확인한 전제 (2026-12-26, 27.3.1의 iPad Pro 11형과 iPhone 16. 저장소 밖의 복사본에 시험 코드를 넣고 실제 방송으로 확인)
| 전제 | 결과 |
| :--- | :--- |
| iOS 기본 PiP(`AVPlayerViewController`)에 우리 자막이 나오나 | 안 나온다. 영상만 나오고 `contentOverlayView`는 빠진다 |
| `AVPlayerLayer`의 자막 미리보기(`setCaptionPreviewProfileID`, 26.4부터) | 앱 안에서는 글자가 나오지만 PiP 창에는 나오지 않는다 |
| 화상 통화용 PiP에 `AVPlayerLayer`와 자막 뷰 | 자막은 나오지만 앱이 뒤로 가면 영상이 검다 |
| 화상 통화용 PiP에 영상 프레임(`AVPlayerItemVideoOutput` -> `AVSampleBufferDisplayLayer`)과 자막 뷰 | 둘 다 나온다. 하지만 헤더에 "화상 통화 중에만 써야 한다"고 적혀 있고 재생/일시정지 버튼이 없다 |
| **영상용 PiP(`ContentSource(sampleBufferDisplayLayer:playbackDelegate:)`)** | **이 방식을 쓴다.** 레이어에 얹은 자막 뷰는 PiP 창에 나오지 않지만, 프레임에 자막을 직접 그리면 나온다. 앱이 뒤에 있어도 초당 30장이 유지된다. 암호화(AES-128)된 KBS에서도 된다 |
| 저절로 시작 (`canStartPictureInPictureAutomaticallyFromInline`) | 된다. 단 (1) 재생을 시작한 뒤 `invalidatePlaybackState()`를 불러야 한다. 부르지 않으면 멈춘 것으로 보고 시작하지 않는다. (2) 레이어에 그림이 한 장은 있어야 한다. 비어 있으면 `PGPegasusErrorDomain -1003`으로 실패한다. 검은 프레임 한 장이면 되고, 레이어가 영상 뒤에 가려져 있어도 된다 |
| 앱으로 돌아올 때 닫기 | 저절로 닫히지 않는다. `willEnterForeground`에서 부른 `stopPictureInPicture()`는 무시되고 `didBecomeActive`에서 부르면 닫힌다 |
| 닫은 뒤의 화면 | 그냥 두면 PiP의 마지막 프레임이 앱의 영상 위에 남는다. 레이어 뷰를 맨 뒤로 보내고 `flush(removingDisplayedImage: true)`를 하면 사라진다. 두 번 드나들어도 정상이다 |
| 앱이 뒤에 있을 때 인식과 번역 | PiP 중에는 계속 된다. KBS와 일본어(QVC Japan)를 PiP로 45초쯤 보는 동안 번역 실패와 멈춤 0, 늦은 자막 0. `UIBackgroundModes`의 `audio`와 `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`를 넣은 상태다 |
| 두 알림의 순서 | 여러 번 시험했을 때 늘 `willStart`가 `didEnterBackground`보다 먼저 왔다 |
| PiP가 시작되지 않은 채 뒤로 가면 | 위 두 설정 때문에 소리가 계속 난다. 직접 멈춰야 한다 |
| 부담 | iPad에서 앱 안에서 볼 때 CPU 1~4%, PiP용 프레임을 그릴 때 15~27%. 메모리는 약 10MB 는다. 그래서 PiP일 때만 그린다 |
| PiP 창 크기 바꾸기 | [미확인] iPadOS 27 설명서에는 손가락을 펼치면 커지고 오므리면 작아진다고 되어 있다. 하지만 사용자가 iPad에서 해 보니 우리 방식도 iOS 기본 PiP도 바뀌지 않았다. 창은 늘 폭 466pt로 떴다. 이미 최대 크기라서 펼쳐도 그대로일 수 있으나 추정이다. LAP-M3에서 다른 앱과 비교한다 |
| 자리를 바꿔도 영상이 이어지나 | 된다. `ForEach([0, 1] 또는 [1, 0], id: \.self)`로 순서만 바꾸면 위아래 바꾸기, 목록 감추기, 회전 동안 영상 뷰가 한 번만 만들어지고 멈춤이 없다 (iPad) |
| 영상을 끄는 동작이 기본 재생 화면의 동작과 부딪히나 | 안 부딪힌다. `simultaneousGesture(DragGesture)`로 사용자가 iPad에서 직접 끌어 위아래로 바꿨다 (80pt 넘게 끌면 바뀌고 74pt는 무시) |

## 2. 전체 흐름
```
가로 (폭 > 높이)                      세로
+------+-----------------+           +---------+      +---------+
| 목록 | 영상            |           | 영상    | 끌기 | 목록    |
|      | 영상 아래 줄    |           | 아래 줄 | <--> | 영상    |
+------+-----------------+           | 목록    |      | 아래 줄 |
 버튼으로 목록을 보이고 감춤         +---------+      +---------+

앱 안에서 재생 -> 검은 프레임 한 장만 넣어 둠 (그리지 않음)
홈으로 나감 / PiP 버튼 -> willStart: 초당 30장, 영상 프레임 + 자막 -> PiP 창
앱으로 돌아옴 (didBecomeActive) -> 닫음 -> 그리기를 멈추고 레이어를 비움
PiP 창의 X를 누름 -> 앱이 뒤에 있으면 재생을 멈춤 (지금 앱을 나갔을 때와 같음)
```

## 3. 단계별 상세
### 1) 배치 (`App.swift`의 `ContentView`)
- 지금 두 곳에 나뉜 `list`(`if wide`, `if !wide`)를 `ForEach` 하나로 합친다. 순서는 가로거나 `videoBelow`면 [목록, 영상], 아니면 [영상, 목록]. 목록 뷰도 하나로 유지되어 회전해도 스크롤 위치가 남는다. 바꿀 때 `withAnimation`을 쓴다.
- **목록 보이기/감추기 (가로)**: `@AppStorage("listHidden")`. 처음 값은 iPhone이면 감춤, iPad면 보임 (LAP-Q2). 감출 때 목록 뷰를 없애지 않고 폭을 0으로 하고 `clipped()`, `accessibilityHidden(true)`를 준다. 없애면 스크롤 위치가 처음으로 돌아간다.
  - 버튼은 영상 아래 줄의 맨 왼쪽에 둔다 (`sidebar.left`, "채널 목록", 가로에서만).
- **iPhone 가로** (높이 500 미만. 지금의 `videoOnly` 조건):
  - 목록을 켜면 목록(폭 280), 영상, 영상 아래 줄이 나온다.
  - 감추면 영상 아래 줄 없이 영상만 나온다. 다시 켤 버튼은 영상 왼쪽에 폭 44의 세로 칸을 두고 그 안에 놓는다. iPhone 16에서 안전 영역 안은 약 734x372이고 높이에 맞춘 16:9 영상의 폭은 약 661이라, 44를 빼도 영상 크기가 줄지 않는다.
  - 배경은 목록이 보이면 시스템 배경, 감추면 지금처럼 검정이다.
- **위아래 바꾸기 (세로)**: `@AppStorage("videoBelow")`, 처음 값은 위.
  - `PlayerView`에 `simultaneousGesture(DragGesture(minimumDistance: 20))`를 붙인다. 끄는 동안 영상과 영상 아래 줄이 손가락을 따라가고(`offset`, `zIndex(1)`), 놓을 때 세로로 80pt 넘게 끌었고 가로보다 세로 이동이 크면 끈 방향으로 옮긴다. 아니면 제자리로 돌아간다. 가로 화면에서는 아무 일도 하지 않는다.
  - 끌 수 없는 사용자를 위해 "더 보기" 메뉴에 "영상을 아래로" / "영상을 위로"를 둔다 (세로에서만).
  - 영상 아래 줄은 늘 영상 바로 아래에 붙는다.

### 2) PiP 창 (`PiP.swift` 새 파일)
`AVPictureInPictureController`, 프레임을 그리는 뷰, 두 대리자를 한 클래스에 둔다. `PlayerView.Coordinator`가 하나 가진다.
- **만들기**: `AVPictureInPictureController.isPictureInPictureSupported()`가 거짓이면 만들지 않고 버튼도 감춘다. `layerClass`가 `AVSampleBufferDisplayLayer`인 뷰를 `contentOverlayView`에 투명하게(`alpha 0`) 넣고 (변경: 처음 계획은 `controller.view`의 맨 뒤. 전체 화면에서 닫히지 않았다. 이유는 구현 노트) 검은 프레임(1280x720) 한 장을 넣는다. `requiresLinearPlayback = true`, `canStartPictureInPictureAutomaticallyFromInline = true`.
  - `AVPlayerViewController.allowsPictureInPicturePlayback`은 `false`로 둔다. 켜면 자막 없는 PiP 버튼이 따로 생긴다.
- **재생 상태 알리기**: `AVPlayer.rateDidChangeNotification`과 `$player`가 바뀔 때마다 `invalidatePlaybackState()`. 재생 범위는 `(-무한, +무한)`(생방송), 멈춤 여부는 `rate == 0`. PiP 창의 재생/일시정지는 `player.play()` / `pause()`를 부른다. 건너뛰기는 아무것도 하지 않고 `completion`을 부른다.
- **그리기 (PiP일 때만)**: `willStart`에서 시작하고 `didStop`이나 시작 실패에서 끝낸다.
  - 초당 30번 도는 `Timer`. `CADisplayLink`는 앱이 뒤에 있으면 돌지 않는다.
  - 지금 항목에 `AVPlayerItemVideoOutput`(32BGRA, IOSurface)을 붙인다. 다시 연결하면 항목이 바뀌므로 매번 확인해 새 항목에 다시 붙인다.
  - `hasNewPixelBuffer`면 프레임을 꺼내 자막 상자를 그리고 `kCMSampleAttachmentKey_DisplayImmediately`를 붙여 넣는다. `sampleBufferRenderer.status`가 `failed`면 먼저 `flush()`한다.
  - 자막 그림은 글자나 크기가 바뀔 때만 다시 만든다 (`BoxedLabel`을 `UIGraphicsImageRenderer`로). 프레임에는 `CGContext`로 그 그림만 얹는다. 아래쪽 5% 위, 폭은 90%까지다.
  - 글자 크기는 `pipFontSize`(아래 4절)로 정한다. 창 크기는 `didTransitionToRenderSize`가 준다.
  - 재생 상태(`status`: "다시 연결하는 중", "재생할 수 없습니다")가 있으면 자막 대신 위쪽 가운데에 보여준다 (변경: 가운데는 iOS의 재생 버튼이 가린다). 항목이 없어 새 프레임이 오지 않을 때는 검은 프레임에 그린다. 창이 멈춘 그림으로 남지 않게 한다.
  - `isPictureInPictureSuspended`면 (화면 잠금 등) 그리지 않는다.
- **끝내기**: 비디오 출력을 항목에서 떼고, 뷰를 다시 투명하게 하고, `flush(removingDisplayedImage: true)`, 끝나면 검은 프레임을 다시 넣는다 (다음 자동 시작을 위해).
- **닫기**: `didBecomeActive`에서 PiP가 켜져 있으면 `stopPictureInPicture()`. 앱 안에서 버튼으로 시작한 뒤 제어 센터를 열었다 닫아도 이 알림이 오므로, 뒤로 갔다 온 경우(`didEnterBackground`를 받은 뒤)에만 닫는다. `restoreUserInterface...`는 바로 `completion(true)`.
- **버튼**: 영상 아래 줄에 둔다 (`pip.enter`, "PiP로 보기"). 채널이 없으면 감춘다. 앱 안에서 PiP인 동안 누르면 닫는다 (`pip.exit`).

### 3) 재생과 앱 상태 (`Captioner.swift`)
- `@Published var pip = false`: `willStart`에서 참, `didStop`과 시작 실패에서 거짓. 바꾸는 곳은 `PiP.swift` 하나다.
- `inBackground`를 `applicationState == .background && !pip`으로 바꾼다. 그러면 PiP 중에도 다시 연결, 자막 다시 열기, 멈춤 판단이 앱 안에서와 같이 돈다.
- `newPlayer()`에 `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`. `Info.plist`에 `UIBackgroundModes` = `audio`.
- **PiP 없이 뒤로 가면 멈춘다**: `didEnterBackground`에서 `pip`이 거짓이면, 또는 앱이 뒤에 있을 때 PiP가 닫히거나 시작에 실패하면 `leftAt = .now`로 하고 `player.pause()`. 이때 `inBackground`가 참이라 `rateChanged`가 사용자의 일시정지로 세지 않고, 돌아오면 지금처럼 이어서 재생한다 (30초가 넘었으면 다시 연다).
- `returned()`: PiP로 보다가 돌아왔으면 방송이 이어지고 있으므로 아무것도 하지 않는다 (`leftAt`이 없다).
- **음성 출력 떼기**: `attach`와 자막 작업의 정리가 `item.outputs.forEach(item.remove)`로 모든 출력을 뗀다. 그대로 두면 PiP의 비디오 출력까지 떨어져 그림이 멈춘다. `AVPlayerItemSampleBufferOutput`만 떼게 두 곳을 고친다.
- **모델 받기**: 번역 모델 확인 창은 PiP로 앱이 뒤에 있을 때도 뜨지 않는다. 기다리는 조건을 `fullScreen`에서 `fullScreen || applicationState != .active`로 넓히고 문구를 "앱 화면으로 돌아오면 자막 모델을 받습니다"로 바꾼다.

### 4) 문서
- README: 쓰는 법에 배치와 PiP를 더하고, "알아둘 점"에서 PiP를 지원하지 않는다는 말을 뺀다. PiP가 앱 안에서 볼 때보다 배터리를 더 쓴다는 것과, 저절로 시작하는 것을 iOS 설정(화면 속 화면 자동 시작)에서 끌 수 있다는 것을 적는다.

## 4. 공통 모듈
- `pipFontSize(frame: Double, window: Double) -> Double` (`Cues.swift`, 순수 함수): 프레임 높이의 7%와 화면에서 16pt로 보이는 크기 중 큰 것. 식은 `frame * max(0.07, 16 / window)`, 창 높이를 모르면(0) `frame * 0.09`. 창이 작아져도 글자를 읽을 수 있고 커지면 화면을 덜 가린다.
- `Overlay`의 `BoxedLabel`을 PiP에서도 쓴다 (`private`을 뺀다).
- 시험: `videoBelow`와 `listHidden`은 앱 인수(`-videoBelow YES`)로도 바뀌는지 먼저 확인하고, 되면 화면 확인에 쓴다.
- 기기 확인 방법 (Mac에서): 앱을 뒤로 보내기 `xcrun devicectl device process launch --device <UDID> com.apple.Preferences`, 돌아오기는 앱의 번들 ID로 같은 명령, 회전 `xcrun devicectl device orientation set --device <UDID> landscapeLeft`, 화면 찍기 `xcrun devicectl device capture screenshot --device <UDID> --destination <파일>.png`. 찍은 화면에는 개인 정보가 나올 수 있어 저장소에 넣지 않는다.
- XCUITest는 쓰지 못한다. 무료 개발자 프로필은 기기마다 앱을 3개까지만 설치할 수 있어 시험용 앱이 거부됐다. 손동작은 사용자가 확인한다.

## 5. 구현 구조
| 파일 | 바꿀 내용 |
| :--- | :--- |
| `MySplayer/App.swift` | 3-1의 배치, 끌기, 버튼 두 개, 메뉴 항목 |
| `MySplayer/PiP.swift` | 새 파일. 3-2 |
| `MySplayer/Player.swift` | `Coordinator`가 PiP를 만든다. `BoxedLabel` 공개 |
| `MySplayer/Captioner.swift` | 3-3 |
| `MySplayer/Info.plist` | `UIBackgroundModes` |
| `MySplayer/Cues.swift`, `tests/test_cues.swift` | `pipFontSize`와 시험 |
| `README.md`, `Version.xcconfig` | 3-4, 0.3.0 |

- 외부 의존성은 없다. `MySplayer/`는 폴더 동기화라 `project.pbxproj`는 고치지 않는다.

## 6. 결정 사항
- **LAP-Q1** PiP를 어떻게 시작할까? - A. 자동 + 버튼 (추천) / B. 버튼으로만 / C. 자동으로만
  - [확정] A. 다른 영상 앱과 같은 방식이고, 자동이 싫으면 iOS 설정에서 끌 수 있다.
- **LAP-Q2** iPhone 가로에서 채널 목록의 처음 상태는? - A. 감춘 채 시작 (추천) / B. 보이는 채 시작
  - [확정] A. 목록을 켜면 영상 폭이 약 60%로 준다. 한 번 바꾸면 기기가 기억한다.

## 7. 마일스톤
| # | 내용 | 완료 기준 |
| :--- | :--- | :--- |
| LAP-M1 | 가로 목록 보이기/감추기, 세로 위아래 바꾸기 | 두 기기에서 화면을 찍어 확인: iPhone 가로는 처음에 영상만, 버튼을 누르면 목록과 영상 아래 줄이 함께 보이고 잘리는 것이 없다. iPad 가로는 처음에 목록이 보인다. 감췄다 보여도 목록의 스크롤 위치가 그대로다. 앱을 다시 켜도 두 설정이 남는다. 자리 바꾸기, 감추기, 회전을 이어서 해도 재생 멈춤 0. 사용자가 iPhone에서 영상을 끌어 위아래로 바꾸고, 탭하면 기본 조작이 그대로 나온다. 세로로 영상이 아래일 때 검색 자판을 띄워도 목록과 영상이 보인다 |
| LAP-M2 | 자막이 나오는 PiP | 로직 시험: `pipFontSize` (작은 창 147 -> 프레임의 10.9%, 큰 창 262 -> 7%, 0 -> 9%). 두 기기에서 KBS 1TV와 일본어 방송을 자막과 함께 재생하다 설정 앱으로 나가면 PiP가 저절로 뜨고, 60초 동안 자막이 바뀌고 번역 실패와 멈춤 0. 돌아오면 닫히고 앱 화면에 남는 그림이 없다. 세 번 되풀이해도 같다. 자막을 끈 채로도 PiP가 된다. 버튼으로 앱 안에서 시작하고 닫을 수 있다 |
| LAP-M3 | PiP의 예외와 창 크기 | 두 기기에서: PiP 창의 X로 닫으면 소리가 멈추고, 앱에 돌아오면 이어진다. 일시정지한 채 나가면 PiP가 뜨지 않고 소리도 나지 않는다. PiP 중 `-kbsURL`을 막은 다시 연결이나 없는 주소에서 상태 문구가 창에 보인다. PiP 중 자막 모드로 다시 열려도 그림이 멈추지 않는다. PiP 중 채널을 바꾸면 새 방송이 나온다. 전체 화면에서 나가도 PiP가 뜬다 (안 되면 원인과 함께 한계로 적는다). PiP 중 화면을 잠갔다 풀어도 앱이 죽지 않고, 잠근 동안의 소리가 어떻게 되는지 적는다. **창 크기**: 사용자가 두 기기에서 창을 펼치고 오므려 보고, 바뀌면 `didTransitionToRenderSize`에 따라 자막 크기가 맞춰진다. 바뀌지 않으면 같은 기기에서 Safari나 Apple TV의 PiP와 비교한다. 다른 앱만 바뀌면 우리 앱의 설정(`requiresLinearPlayback`, 재생 범위, `preferredContentSize` 등)에서 원인을 찾아 고치고, 다른 앱도 안 바뀌면 iPadOS의 동작으로 적는다 |
| LAP-M4 | 회귀 확인, 문서, 버전 | 로직 시험과 서명 없는 기기용 빌드 통과. 전체 화면 자막, 앱을 8초와 40초 나갔다 오기(PiP 없이), 회전이 지금과 같다. iPad에서 KBS 1TV를 PiP로 15분 재생해 멈춤, 메모리, 발열을 남긴다. README, 0.3.0 |
