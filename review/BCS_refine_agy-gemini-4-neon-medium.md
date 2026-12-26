# [BCS] 리뷰 반영

## 2026-12-26 BCS_review_codex-gpt-6.3-astra.md (대상 커밋 7a98392)

| ID | 판단 | 처리 |
| :--- | :--- | :--- |
| BCS-R1 | 타당 (코드 확인: `Captioner.swift:434`에서 `recognizer`가 `prepared`를 확인하지 않고 `translationStatus == .unsupported`를 조회함) | [확정] `recognizer`의 `.unsupported` 검사에도 `!prepared.contains(source.minimalIdentifier)` 조건을 추가 |
| BCS-R2 | 타당 (실기기 로그 확인: TV Tokyo 양쪽 기기 재촉 4~5회) | [확정] D1 (`--goal` 추천안 선택: 완료 기준 유지하고 두 기기에서 재측정 및 원인 기록) |
| BCS-R3 | 타당 (실기기 로그 확인: iPad KBS 1TV 1회차 제때 80.0%) | [확정] D2 (`--goal` 추천안 선택: 95% 기준 유지하고 두 기기에서 반복 측정) |
| BCS-R4 | 일부 타당 (좌우 경계 계산 테스트 부재, 수동 확인 항목 남음) | [확정] `isLeftDrag` 순수 함수를 `Cues.swift`로 분리해 `tests/test_cues.swift`에 경계 테스트 추가. 앱 설정 삭제는 `--goal` 규칙상 사용자 데이터 삭제에 해당하므로 기기 앱을 삭제하지 않고 사용자 수동 확인 항목으로 안내 |

### 결정
- [확정] **D1 (BCS-R2)** TV Tokyo 재촉 횟수 초과 처리 -> 결정: 1번 (현재 완료 기준 유지 후 두 기기 재측정) (`--goal` 추천안 선택. 재측정 결과 iPhone 16에서는 앞선 음성이 27.2초 -> 14.6초로 감소하는 느린 서버 현상으로 20초 미만 구간에서 재촉이 3회 -> 6회로 증가했고, iPad Pro에서는 시작 16.1초 지연 후 제때 100.0% / 여유 최소 4.0초 / 재촉 4회로 확인됨)
- [확정] **D2 (BCS-R3)** KBS 1TV 짧은 구간 제때 비율 검증 -> 결정: 1번 (95% 기준 유지 후 두 기기 반복 측정) (`--goal` 추천안 선택. 추가 측정에서 iPhone 16 100.0%(여유 최소 1.1초), iPad Pro 100.0%(여유 최소 1.1초)로 연속 통과)

### 검증
- Mac 로직 시험 (`tests/test_{cues,channels,library}.swift`): 모두 통과 (`isLeftDrag` 경계 테스트 포함).
- 서명 없는 iOS 빌드 (`xcodebuild ... CODE_SIGNING_ALLOWED=NO build`): `BUILD SUCCEEDED`.
- 실기기 재측정 (2026-12-26, 수정본 설치 후):
  - KBS 1TV 60초: iPhone 16 제때 100.0%(14개, 여유 최소 1.1초, 멈춤 0), iPad Pro 제때 100.0%(18개, 여유 최소 1.1초, 멈춤 0).
  - TV Tokyo 90초: iPhone 16 제때 100.0%(27개, 멈춤 0, 앞선 음성이 27.2초에서 14.6초로 줄어드는 서버 지연으로 재촉 6), iPad Pro 제때 100.0%(29개, 여유 최소 4.0초, 멈춤 0, 시작 16.1초 지연, 재촉 4).
- 문자 규칙 검사: 위반 없음.
