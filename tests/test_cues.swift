// AGENTS.md의 "로직 시험" 명령으로 실행한다.
import Foundation

@main struct Test {
    static func main() {
        // 문장 끝 부호가 있는 단어 뒤에서 나누고, 부호 없이 끝난 것도 남긴다
        let words = [Word(text: "안녕", start: 0, end: 1), Word(text: " 하세요. ", start: 1, end: 2),
                     Word(text: "3.5점", start: 2, end: 3), Word(text: " 입니다", start: 3, end: 4)]
        precondition(sentences(words) == [Cue(start: 0, end: 2, text: "안녕 하세요."), Cue(start: 2, end: 4, text: "3.5점 입니다")])
        precondition(sentences([Word(text: "はい。", start: 0, end: 1), Word(text: "次", start: 1, end: 2)]).count == 2)
        precondition(sentences([Word(text: "。", start: 0, end: 1), Word(text: "...", start: 1, end: 2)]).isEmpty)
        precondition(sentences([]).isEmpty && sentences([Word(text: " ", start: 0, end: 1)]).isEmpty)

        // 짧으면 그대로, 길면 나누되 글자와 전체 시각을 잃지 않는다
        let short = Cue(start: 0, end: 8, text: "가 나 다")
        precondition(split(short) == [short])
        let long = Cue(start: 10, end: 30, text: "가가 나나 다다 라라 마마 바바")
        let parts = split(long)
        precondition(parts.count == 3, "\(parts)")
        precondition(parts.map(\.text).joined(separator: " ") == long.text)
        precondition(parts[0].start == 10 && parts[2].end == 30)
        precondition(zip(parts, parts.dropFirst()).allSatisfy { $0.end == $1.start && $0.start < $0.end })
        precondition(split(Cue(start: 0, end: 20, text: "빈칸없음")).count == 1)
        precondition(split(Cue(start: 0, end: 80, text: "둘 뿐")).count == 2)
        // 단어 길이가 고르지 않아도 나눈다 (ATT-R8)
        precondition(split(Cue(start: 0, end: 12, text: "오늘 날씨입니다")).map(\.text) == ["오늘", "날씨입니다"])
        let uneven = split(Cue(start: 0, end: 24, text: "아주아주아주아주긴단어 가 나 다"))
        precondition(uneven.count == 3 && uneven.allSatisfy { !$0.text.isEmpty && $0.start < $0.end }, "\(uneven)")

        precondition(caption(parts, at: 10) == parts[0].text)
        precondition(caption(parts, at: 30) == "" && caption([], at: 0) == "")

        var leads = Leads()
        precondition(leads.onTime(late: 0) == 0 && leads.onTime(late: 1) == 0)
        [-1, 0, 2, 5].forEach { leads.add($0) }
        precondition(leads.onTime(late: 0) == 0.75)
        // 밀린 문장이 있으면 95% 판정이 바뀐다 (ATT-R2)
        var nine = Leads()
        (0..<9).forEach { _ in nine.add(1) }
        precondition(nine.onTime(late: 0) == 1 && nine.onTime(late: 1) == 0.9)
        // 번역에 실패한 자막은 제때가 아니다 (PAR)
        nine.add(1, translated: false)
        precondition(nine.onTime(late: 0) == 0.9 && nine.failed == 1)
        var broken = Leads()
        broken.add(5, translated: false)
        precondition(broken.onTime(late: 0) == 0 && broken.text(late: 0) != "자막 없음")
        // 재생 전에 더 기다릴 시간
        precondition(holdLeft(since: 0, ahead: 17) == 3 && holdLeft(since: 0, ahead: 20) == 0 && holdLeft(since: 15, ahead: 5) == 0)
        precondition(holdLeft(since: 4, ahead: 19.96) == 0 && holdLeft(since: 4, ahead: 19) == 1)
        precondition(holdLeft(since: 5, ahead: 5) == 10 && holdLeft(since: 20, ahead: 30) == 0)
        // 방송을 기다린 시간 (STO): 표시가 그대로면 20초에 20 이상, 바뀌거나 줄면 0부터, reset 뒤 0
        var waited = Waiting()
        waited.add(1, mark: [0, 0, 0])
        precondition(waited.seconds == 0)
        for _ in 0..<20 { waited.add(1, mark: [0, 0, 0]) }
        precondition(waited.seconds >= 20)
        waited = Waiting()
        for _ in 0..<20 { waited.add(1, mark: [10, 100, 5]) }  // 첫 틱 0 + 19초
        precondition(waited.seconds == 19)
        waited.add(1, mark: [10, 200, 5])  // 19초에 바이트가 바뀌면 0부터
        precondition(waited.seconds == 0)
        for _ in 0..<19 { waited.add(1, mark: [10, 200, 5]) }
        precondition(waited.seconds == 19)
        waited.add(1, mark: [0, 200, 5])  // 받은 구간이 줄어도 0부터
        precondition(waited.seconds == 0)
        waited.add(1, mark: [0, 200, 5])
        precondition(waited.seconds == 1)
        waited.reset()
        precondition(waited.seconds == 0)
        // PiP의 글자 크기 (LAP): 작은 창은 16pt, 큰 창은 7%, 모르면 9%
        precondition(abs(pipFontSize(frame: 720, window: 147) / 720 - 0.109) < 0.001)
        precondition(pipFontSize(frame: 1000, window: 262) == 70 && pipFontSize(frame: 1000, window: 0) == 90)
        precondition(panelWidth(280, in: 734) == 280 && panelWidth(900, in: 734) == 367 && panelWidth(100, in: 1194) == 240)
        precondition(panelWidth(597, in: 800) == 400 && panelWidth(320, in: 480) == 240)
        // 줄인 창에서 보이는 폭이 그대로면 저장한 폭을 지킨다 (OVL-R4)
        precondition(widened(597, by: 0, in: 800) == 597 && widened(597, by: 40, in: 800) == 597 && widened(597, by: -40, in: 800) == 360)
        precondition(widened(100, by: -40, in: 800) == 100 && widened(320, by: 40, in: 1194) == 360)
        let phone = CGRect(x: 77, y: 0, width: 698, height: 393), pad = CGRect(x: 0, y: 81, width: 1194, height: 672)
        precondition(uncovered(phone, left: 0, bottom: .infinity) == phone)
        precondition(uncovered(phone, left: 339, bottom: .infinity) == CGRect(x: 339, y: 0, width: 436, height: 393))
        precondition(uncovered(pad, left: 320, bottom: 406) == CGRect(x: 320, y: 81, width: 874, height: 325))
        precondition(uncovered(phone, left: 800, bottom: -1).size == .zero)
        // 자막이 들어갈 곳은 아래 여백을 빼도 위로 벗어나지 않는다 (OVL-R2)
        let room = uncovered(phone, left: phone.minX, bottom: phone.maxY - phone.height * 0.05)
        precondition(room.minY == 0 && abs(room.height - 373.35) < 0.001)
        func change(_ action: DragAction) -> Double { if case .volume(let change) = action { change } else { .nan } }
        func bright(_ action: DragAction) -> Double { if case .brightness(let change) = action { change } else { .nan } }
        precondition(dragAction(x: -3, y: -149, speed: -1713, wide: false) == .swap(below: false))
        precondition(dragAction(x: 11, y: 241, speed: 3185, wide: false) == .swap(below: true))
        precondition(abs(change(dragAction(x: -3, y: 28, speed: 240, wide: false)) + 0.093) < 0.001)
        precondition(abs(change(dragAction(x: -2, y: -235, speed: -728, wide: true)) - 0.783) < 0.001)
        precondition(change(dragAction(x: 0, y: -200, speed: -3000, wide: true)) > 0)
        precondition(dragAction(x: 150, y: 10, speed: 0, wide: true) == .list(show: true))
        precondition(dragAction(x: -150, y: 10, speed: 0, wide: true) == .list(show: false))
        precondition(dragAction(x: 60, y: 0, speed: 0, wide: true) == .none && dragAction(x: 150, y: 10, speed: 0, wide: false) == .none)
        // 왼쪽 절반 끌기는 밝기, 단 왼쪽에서도 빠르게 쓸기(세로)와 옆으로 밀기(가로)가 우선한다 (BCS)
        precondition(abs(bright(dragAction(x: -3, y: 28, speed: 240, wide: false, left: true)) + 0.093) < 0.001)
        precondition(abs(bright(dragAction(x: -2, y: -235, speed: -728, wide: true, left: true)) - 0.783) < 0.001)
        precondition(bright(dragAction(x: 0, y: -200, speed: -3000, wide: true, left: true)) > 0)
        precondition(dragAction(x: -3, y: -149, speed: -1713, wide: false, left: true) == .swap(below: false))
        precondition(dragAction(x: 11, y: 241, speed: 3185, wide: false, left: true) == .swap(below: true))
        precondition(dragAction(x: 150, y: 10, speed: 0, wide: true, left: true) == .list(show: true))
        precondition(dragAction(x: -150, y: 10, speed: 0, wide: true, left: true) == .list(show: false))
        precondition(dragAction(x: 60, y: 0, speed: 0, wide: true, left: true) == .none)
        // 목록이 닫히거나 열린 상태에서 영상 왼쪽/오른쪽 절반 경계 판정 (BCS-R4)
        precondition(isLeftDrag(startX: 199, free: CGRect(x: 0, y: 0, width: 400, height: 800), covered: 0))
        precondition(!isLeftDrag(startX: 200, free: CGRect(x: 0, y: 0, width: 400, height: 800), covered: 0))
        precondition(isLeftDrag(startX: 599, free: CGRect(x: 100, y: 0, width: 800, height: 400), covered: 200))
        precondition(!isLeftDrag(startX: 600, free: CGRect(x: 100, y: 0, width: 800, height: 400), covered: 200))
        precondition(median([]) == 0 && median([3, 1, 2]) == 2 && median([0.2, 4]) == 2.1 && median([-1, 0, 2, 5]) == 1)
        print("cues test: OK")
    }
}
