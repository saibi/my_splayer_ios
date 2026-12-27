# [STO] 느린 방송을 20초에 끊지 않기

## 1. 목표
방송을 받고 있는데도 재생 준비가 20초 안에 끝나지 않으면 연결을 버리는 문제를 고친다. 데이터가 들어오는 동안은 기다리고, 정말로 아무것도 오지 않을 때만 20초에 포기한다.

- 버전: 0.5.0 -> 0.5.1 (버그 수정)
- 범위 밖: 서버가 실시간보다 느려 계속 볼 수 없는 방송, 재생을 미루는 시간(`holdLeft`의 20초 앞섬 / 최대 15초)과 다시 연결 횟수, 자막 품질

### 확인한 것 (2026-12-27, iPad Pro 11형 M1, 0.5.0)
**실제 Fuji TV**: 9번 중 1번 걸렸다. 녹화하던 1번은 22.2초에 끊기고 32.2초에 재생됐다. 이어서 연 8번은 모두 첫 연결에서 6.4~15.3초(8.5 / 10.8 / 6.4 / 14.0 / 12.5 / 10.1 / 15.3 / 8.0)에 재생됐다. 서버가 느린 순간에만 걸린다.

**속도를 늦춘 중계** (부록. Fuji TV를 그대로 받아 조각만 천천히 준다. 방송 자체가 초당 약 150~200KB다):

| 조건 | 지금 코드 |
| :--- | :--- |
| 300KB/s, 자막 켬, 1번 | 준비에 16초 넘게 걸려 20.7초에 재생 |
| 220KB/s 자막 켬 2번 / 끔 1번, 160KB/s 자막 켬 1번 / 끔 1번 | 5번 모두 네 번의 연결이 20초씩에 끊겨 "재생할 수 없습니다" |

**원인**: `watch`는 `item.status == .unknown`인 시간도 `waited`에 더하고 20초에 `"20초 동안 방송을 받지 못했습니다"`를 던진다. 느린 방송은 조각 2~3개를 받을 때까지 `.unknown`이다. 끊긴 순간에도 `loadedTimeRanges`, `accessLog`의 바이트, 꺼낸 음성(`pulledTo`)은 늘고 있었다. 다시 연결하면 받은 것을 버리고 처음부터 받으므로 같은 일이 되풀이된다. 자막과는 관계없다.

**고칠 방향 시험** (받은 것이 늘면 `waited`를 0으로):

| 신호 | 결과 |
| :--- | :--- |
| 받은 구간의 끝이 전보다 커짐 | 부족하다. 220KB/s 자막 끔은 50.9초에 열렸지만, 자막 켬은 여전히 끊겼다. 받은 구간이 비었다 다시 차서, 늘어도 전의 최댓값을 못 넘을 때가 있다 |
| **받은 구간의 끝, 바이트, `pulledTo` 중 하나라도 바뀜** | 처음 25초만 200KB/s이고 그 뒤 빠른 방송 3번: 새 방식은 모두 첫 연결에서 31.8 / 42.6 / 41.8초에 재생. 지금 방식은 44.8초(다시 연결 1번) / 실패 / 43.9초(다시 연결 1번) |
| 위와 같음, 13초부터 32초 동안 조각을 멈춤 | 멈춘 뒤 약 20초(34.0초)에 끊고 다시 연결해 59.3초에 재생. 정말 끊긴 방송은 지금처럼 포기한다 |

- 새 방식에서 진전 없이 기다린 가장 긴 시간은 9.9초였다 (조각 사이의 빈틈). 20초 기준은 그대로 두어도 여유가 있다.
- 새 방식 3번 중 2번은 재생 직후 앞선 음성이 0.8초와 6.0초로 짧았고, 그중 1번은 자막 4개 중 1개가 늦었다 (지금 방식은 20초 이상). 기다리는 동안 방송이 지나가 뒤쪽부터 재생된 것이다. 열리지 않는 것보다 낫다고 보고 범위 밖에 둔다. 구현 뒤 측정에 기록한다.

## 2. 전체 흐름
`watch`가 0.1초마다 확인 -> 재생 중이면 0으로 -> 기다리는 중이면 받은 것의 표시(구간 끝, 바이트, `pulledTo`)를 앞의 것과 비교 -> 바뀌었으면 0으로, 같으면 0.1초 더함 -> 20초가 되면 지금과 같은 오류 -> `keepPlaying`이 다시 연결

## 3. 단계별 상세
### 1) 기다린 시간 세기 (`Cues.swift`)
- 화면과 AVFoundation 없이 시험할 수 있게 작은 구조체로 뺀다.
  ```swift
  /// 방송이 오지 않은 채 기다린 시간. 받은 것(mark)이 바뀌면 처음부터 센다 (STO)
  struct Waiting {
      private(set) var seconds = 0.0
      private var last: [Double] = []
      mutating func add(_ step: Double, mark: [Double]) {
          seconds = mark == last ? seconds + step : 0
          last = mark
      }
      mutating func reset() { seconds = 0 }
  }
  ```
- 커졌는지가 아니라 **바뀌었는지**를 본다 (위 시험의 첫 줄).

### 2) `watch`에 쓰기 (`Captioner.swift`)
- `waited`를 `Waiting`으로 바꾼다. 재생 중이면 `reset()`, 기다리는 중(지금 조건 그대로)이면 `add(0.1, mark:)`.
- mark는 `[loadedTimeRanges 끝의 최댓값 (없으면 0), accessLog 바이트 합, pulledTo ?? 0]`. 바이트는 모를 때 음수라 `max(0, _)`로 더한다. 숫자가 아닌 시각(NaN)은 자기 자신과도 달라 영원히 0으로 되돌리므로 0으로 바꾼다.
- 재생 도중에 멈춰 기다릴 때도 같은 코드가 적용된다. 따로 나누지 않는다.
- 오류 문구와 20초는 그대로 둔다.

## 4. 공통 모듈
없음. 다시 연결(`keepPlaying`)과 `holdLeft`는 건드리지 않는다.

## 5. 구현 구조
- 고치는 파일: `MySplayer/Cues.swift`, `MySplayer/Captioner.swift`, `tests/test_cues.swift`, `Version.xcconfig`
- 새 의존성, 설정, 화면 변화 없음

## 6. 결정 사항
- **STO-Q1** 데이터가 조금씩 계속 들어올 때 한 번의 연결을 얼마나 오래 기다릴까 - `[확정]` 끝없이 기다린다. 받는 동안은 버리지 않고, 사용자는 언제든 다른 채널을 고를 수 있다. 전체 시간 제한은 두지 않는다 (재생 전 60초 제한은 시험에서 50.9초에 열린 적이 있어 빠듯하고, 넘으면 받은 것을 버려서 기각)

## 7. 마일스톤
| # | 내용 | 완료 기준 |
| :--- | :--- | :--- |
| STO-M1 | `Waiting`과 `watch` 고치기, 버전 0.5.1 | 로직 시험: 표시가 그대로면 20초에 20 이상, 19초에 바뀌면 0부터, 값이 줄어도 0부터, `reset` 뒤 0. `AGENTS.md`의 로직 시험 전체 통과, 기기용 빌드 성공 |
| STO-M2 | 느린 방송 확인 (부록의 중계, iPad Pro 11형) | 처음 25초만 200KB/s로 3번: 모두 "20초 동안" 없이 첫 연결에서 재생. 13초부터 32초 동안 멈춤 1번: 멈춘 뒤 20초 안팎에 끊고 다시 연결해 재생. 재생 직후 앞선 음성과 제때 비율을 기록 |
| STO-M3 | 원래 방송 확인 (iPhone 16, iPad Pro 11형) | QVC와 Fuji TV를 자막 켜고 30초씩: 재생됨, QVC는 제때 95% 이상, 멈춤 0. 없는 주소는 지금처럼 다시 연결 뒤 실패로 끝남 |

## 부록: 속도를 늦추는 중계
Mac에서 `python3 -I slow.py <방송 주소> <Referer> 8765`로 켜고 앱은 `-url http://<Mac의 IP>:8765/fujitv.m3u8`로 연다 (목록과 조각 이름이 `fujitv`로 시작하고 조각 주소가 상대 주소인 방송만). 속도는 `curl http://127.0.0.1:8765/rate/200000`(초당 바이트, 0이면 멈춤)으로 도중에 바꾼다. 같은 네트워크에 열리므로 확인이 끝나면 끈다. 저장소에는 파일로 넣지 않는다.
```python
import sys, time, threading, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
base, ref, port = sys.argv[1].rsplit('/',1)[0], sys.argv[2], int(sys.argv[3])
rate = [300_000]; lock = threading.Lock(); cache = {}; t0 = [time.time()]
def get(name):
    r = urllib.request.Request(base + '/' + name, headers={'Referer': ref, 'User-Agent': 'AppleCoreMedia/1.0'})
    return urllib.request.urlopen(r, timeout=40).read()
class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def do_GET(self):
        p = self.path.split('?')[0].lstrip('/')
        if p.startswith('rate/'):
            rate[0] = int(p[5:]); t0[0] = time.time(); b = b'ok'
        elif '/' in p or not p.startswith('fujitv'): return self.send_error(404)
        else:
            try: b = cache.get(p) or get(p)
            except Exception as e: print('up', e, flush=True); return self.send_error(502)
        ts = p.endswith('.ts')
        if ts: cache[p] = b
        self.send_response(200)
        self.send_header('Content-Type', 'video/mp2t' if ts else 'application/vnd.apple.mpegurl')
        self.send_header('Content-Length', str(len(b))); self.end_headers()
        s = time.time()
        try:
            if ts:
                for i in range(0, len(b), 16384):
                    while rate[0] == 0: time.sleep(0.2)
                    with lock:  # one shared pipe
                        self.wfile.write(b[i:i+16384]); time.sleep(16384 / rate[0])
            else: self.wfile.write(b)
            r = 'ok'
        except Exception as e: r = type(e).__name__
        print(f'{s-t0[0]:6.1f}-{time.time()-t0[0]:6.1f} {p} {len(b)} {r} {self.client_address[0]}', flush=True)
ThreadingHTTPServer(('0.0.0.0', port), H).serve_forever()
```
