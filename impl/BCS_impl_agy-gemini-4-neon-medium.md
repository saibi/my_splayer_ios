# [BCS] 구현 노트

- 계획: plan/BCS_plan_claude-opus-5-6.md
- 구현 커밋: 7a98392

## 아키텍처
| 파일 | 역할 | 변경 내용 |
| :--- | :--- | :--- |
| `MySplayer/Captioner.swift` | 방송 재생 및 자막 파이프라인 | `captionsOn` 기본 켜짐(`UserDefaults.register`), `prepared`로 번역 모델 오판정 회피, 자막 켤 때 `configuredTimeOffsetFromLive = 30초` / `preferredForwardBufferDuration = 40`, `hurry` 여유 기준 8초 -> 5초 |
| `MySplayer/Cues.swift` | 순수 로직 (자막 분할, 제스처 판정) | `isLeftDrag`, `DragAction.brightness(change:)`, `dragAction(..., left:)` 추가 |
| `MySplayer/App.swift` | UI 및 제스처 처리 | `pull`을 `DragGesture.Value?`로 변경, 영상 왼쪽 절반 끌기 시 실시간 밝기 조절 및 가로 밀기/세로 쓸기 시 원복, `volumeSign` 공용 표시 |
| `tests/test_cues.swift` | 로직 단위 시험 | 왼쪽/오른쪽 끌기, 왼쪽에서의 쓸기/밀기 케이스 추가 |
| `run_device.sh`, `README.md`, `Version.xcconfig` | 스크립트/문서/버전 | `-captionsOn` 인수 안내, 자막 기본 켜짐 및 밝기 제스처 설명, 0.5.0 |

## 핵심 설계 결정
- `prepared` 키로 `source.minimalIdentifier`를 사용해 같은 번역 모델 쌍을 쓰는 지역 변형 언어에서도 재사용되도록 함.
- `DragGesture`의 `onChanged`에서 끌기 시작 상태(`dragStart`)를 동기적으로 캡처해 첫 프레임부터 정확한 시작 밝기/볼륨을 표시하고, 취소 시 `@GestureState`의 `pull == nil` 변화로 정리해 마지막 밝기가 유지되도록 함.
- 화면 밝기는 `UIApplication.shared.connectedScenes`의 활성 `UIWindowScene` 우선으로 `screen`을 얻어 사용 중단된 `UIScreen.main`을 피하고, 화면을 못 찾으면 밝기 제스처와 표시를 건너뜀.

## 진행 기록
- BCS-M1: `Captioner.swift`에서 `captionsOn` 기본값을 `UserDefaults.register(defaults: ["captionsOn": true])`로 변경하고 `prepared: Set<String>`을 도입. 두 기기에서 `-captionsOn` 없이 자막 기본 켜짐을 확인했고, 저장소 밖 복사본에서 `translationStatus`가 항상 `.supported`를 반환하도록 수정해 iPhone 16(QVC)에서 1회 재연결 후 번역 자막이 정상 출력되고 되풀이되지 않음을 확인.
- BCS-M2: 자막 켤 때 `configuredTimeOffsetFromLive = 30초`, `automaticallyPreservesTimeOffsetFromLive = false`, `preferredForwardBufferDuration = 40`, `hurry` 기준 5초 적용. 두 기기에서 KBS 1TV(60초)와 일본 4채널(QVC, Weathernews, NHK, TV Tokyo 각 90초) 측정.
- BCS-M3: `Cues.swift`에 `DragAction.brightness`와 `dragAction(..., left:)` 추가, `App.swift`에 왼쪽 절반 실시간 밝기 조절/원복 및 공용 표시 구현, `tests/test_cues.swift`에 케이스 추가 후 Mac 로직 시험 통과.
- BCS-M4: `run_device.sh`, `README.md`, `Version.xcconfig`(0.5.0), `plan/README.md` 갱신. 로직 시험 셋과 서명 없는 iOS 기기용 빌드 통과.
- 리뷰 반영 (`BCS_review_codex-gpt-6.3-astra.md`): `Captioner.recognizer`의 `.unsupported` 검사에 `prepared` 예외 추가(BCS-R1), `isLeftDrag` 경계 계산을 `Cues.swift`로 분리해 단위 시험 추가(BCS-R4), 두 기기에서 KBS 1TV(60초)와 TV Tokyo(90초) 재측정(BCS-R2/R3).

## 계획 대비 변경
| 항목 | 계획 | 최종 구현 | 상황과 근본 이유 |
| :--- | :--- | :--- | :--- |
| 끌기 시작 상태 저장 | `onChange(of: pull != nil)`에서 시작 값 저장 | `DragGesture.onChanged`에서 `dragStart` 구조체로 동기 캡처 + `pull == nil` 변화로 취소 정리 | `@GestureState` 변경 후 `onChange`는 다음 렌더 사이클에 실행되어 첫 프레임 표시가 어긋날 수 있어, 첫 `onChanged`에서 동기 캡처해 깜빡임 없이 시작 밝기/볼륨과 왼쪽 판정을 고정함 |

## 대신 정한 것
| 단계 | 질문 | 고른 안과 이유 | 바꾸려면 |
| :--- | :--- | :--- | :--- |
| 리뷰 (BCS-R2) | TV Tokyo 재촉 횟수 초과 처리 | 1번 (현재 기준 유지 후 재측정). 재측정에서 서버 전송 저하(앞선 음성 27.2초 -> 14.6초)와 시작 지연(16.1초)을 확인함 | `Captioner.hurryLeadThreshold` 또는 `plan/BCS_plan_*.md`의 제외 조건 |
| 리뷰 (BCS-R3) | KBS 1TV 짧은 구간 제때 비율 검증 | 1번 (95% 기준 유지 후 반복 측정). 추가 2회 측정(iPhone/iPad)에서 모두 100.0%, 여유 최소 1.1초 통과 | `Captioner.hurryLeadThreshold` |

## 검증 결과
- Mac 로직 시험 (`tests/test_{cues,channels,library}.swift`): 모두 통과.
- 서명 없는 iOS 빌드 (`xcodebuild ... CODE_SIGNING_ALLOWED=NO build`): `BUILD SUCCEEDED`.
- 문자 규칙 검사: 위반 없음.
- 실기기 검증 (2026-12-26, iPhone 16 / iPad Pro 11형(3세대), `-captionsOn` 인수 생략으로 기본 켜짐 확인, `-muted YES`):

| 채널 (길이) | iPhone 16 (시작 / 앞선 음성 / 자막 / 제때 / 재촉 / 멈춤 / 메모리) | iPad Pro 11형 (시작 / 앞선 음성 / 자막 / 제때 / 재촉 / 멈춤 / 메모리) |
| :--- | :--- | :--- |
| KBS 1TV (60초) | 1회: 1.2초 / 20.7초 / 13개 / 100.0% / 3 / 0 / 102MB; 2회: 1.1초 / 16.9초 / 14개 / 100.0% / 5 / 0 / 102MB | 1회: 1.0초 / 16.9초 / 10개 / 80.0% / 4 / 0 / 105MB; 2회: 1.1초 / 16.9초 / 15개 / 100.0% / 4 / 0 / 105MB; 3회: 1.2초 / 20.9초 / 18개 / 100.0% / 4 / 0 / 105MB |
| QVC Japan (90초) | 1.5초 / 28.4초 / 21개 / 100.0% / 3 / 0 / 105MB | 3.0초 / 31.1초 / 22개 / 100.0% / 2 / 0 / 161MB |
| Weathernews (90초) | 1.4초 / 29.6초 / 10개 / 100.0% / 3 / 0 / 103MB | 5.3초 / 33.2초 / 13개 / 100.0% / 3 / 0 / 159MB |
| NHK General (90초) | 4.2초 / 31.5초 / 14개 / 100.0% / 0 / 0 / 172MB | 4.9초 / 31.9초 / 17개 / 100.0% / 2 / 0 / 173MB |
| TV Tokyo (90초) | 1회: 8.7초 / 25.7초 / 24개 / 100.0% / 4 / 0 / 140MB; 2회: 6.2초 / 27.2->14.6초(서버 지연) / 27개 / 100.0% / 6 / 0 / 150MB | 1회: 30.5초(재연결) / 27.3초 / 34개 / 100.0% / 5 / 0 / 155MB; 2회: 16.1초 / 40.5초 / 29개 / 100.0% / 4 / 0 / 151MB |

- 번역 모델 오판정 검증 (`translationStatus` -> `.supported` 강제 반환 복사본, iPhone 16 QVC 45초): 0.2초 번역 모델 받기 -> 0.8초 완료 -> 1회 재연결 -> 2.1초 재생 시작 -> 자막 11개(번역 실패 0, 멈춤 0), 재연결 되풀이 없음.
- 확인하지 못한 것 (사용자 직접 확인 필요):
  - 두 기기 가로/세로에서 손으로 왼쪽(밝기), 오른쪽(볼륨), 빠르게 쓸기(자리 바꾸기 + 밝기 원복), 옆으로 밀기(목록 + 밝기 원복) 제스처 확인.
  - 일본 채널 하나를 소리와 함께 보며 자막과 말의 일치 확인.
  - iPhone에서 일본 채널을 PiP로 나갔다 돌아와도 자막이 이어지는지 확인.

## 남은 한계
- TV Tokyo처럼 서버 응답이 늦어 시작이 8초 이상 걸리거나 재연결이 발생하면 90초 동안 재촉이 4~5번까지 늘어날 수 있다 (제때 100%, 멈춤 0).
- KBS 1TV처럼 구간이 짧은(약 20초) 방송에서 첫 문장이 매우 길게 이어지면 첫 자막이 늦어질 수 있다.
