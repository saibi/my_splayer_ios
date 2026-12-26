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
        // PiP의 글자 크기 (LAP): 작은 창은 16pt, 큰 창은 7%, 모르면 9%
        precondition(abs(pipFontSize(frame: 720, window: 147) / 720 - 0.109) < 0.001)
        precondition(pipFontSize(frame: 1000, window: 262) == 70 && pipFontSize(frame: 1000, window: 0) == 90)
        precondition(median([]) == 0 && median([3, 1, 2]) == 2 && median([0.2, 4]) == 2.1 && median([-1, 0, 2, 5]) == 1)
        print("cues test: OK")
    }
}
