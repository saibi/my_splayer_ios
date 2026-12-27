// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// 인식 결과를 자막으로 나누고 제때 나왔는지 세는 함수. Foundation만 쓴다 (tests/test_cues.swift가 Mac에서 시험한다).
import Foundation

struct Word {
    var text: String
    let start, end: Double  // 방송 시각(초)
}

struct Cue: Equatable {
    let start, end: Double
    let text: String
}

/// 문장 끝 부호에서 나눈다. 부호는 단어 끝에 붙어 온다
/// ponytail: "Dr." 같은 줄임말에서도 나뉜다. 번역이 자주 틀리면 NLTokenizer로 바꾼다
func sentences(_ words: [Word]) -> [Cue] {
    var cues: [Cue] = [], rest: [Word] = []
    func flush() {
        let text = rest.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        // 음악만 나올 때 부호만 오기도 한다
        if let first = rest.first, let last = rest.last, text.contains(where: { $0.isLetter || $0.isNumber }) {
            cues.append(Cue(start: first.start, end: last.end, text: text))
        }
        rest = []
    }
    for word in words {
        rest.append(word)
        if let last = word.text.trimmingCharacters(in: .whitespacesAndNewlines).last, ".?!。？！".contains(last) { flush() }
    }
    flush()
    return cues
}

/// limit초보다 긴 자막을 빈칸에서 비슷한 길이로 나눈다. 시각은 글자 수에 비례해 어림한다
func split(_ cue: Cue, limit: Double = 8) -> [Cue] {
    let words = cue.text.split(separator: " ")
    let count = min(Int(((cue.end - cue.start) / limit).rounded(.up)), words.count)
    guard count > 1 else { return [cue] }
    var used = [0]  // used[i]는 앞 단어 i개의 글자 수
    for word in words { used.append(used.last! + word.count) }
    let total = Double(used.last!)
    var cuts = [0]
    for part in 1..<count {  // 고르게 나눈 곳에 가장 가까운 빈칸. 남은 조각에 한 단어씩은 남긴다
        let target = total * Double(part) / Double(count)
        cuts.append((cuts.last! + 1...words.count - count + part).min { abs(Double(used[$0]) - target) < abs(Double(used[$1]) - target) }!)
    }
    cuts.append(words.count)
    func time(_ cut: Int) -> Double { cut == words.count ? cue.end : cue.start + (cue.end - cue.start) * Double(used[cut]) / total }
    return zip(cuts, cuts.dropFirst()).map { Cue(start: time($0), end: time($1), text: words[$0..<$1].joined(separator: " ")) }
}

func caption(_ cues: [Cue], at time: Double) -> String {
    cues.last { $0.start <= time && time < $0.end }?.text ?? ""
}

/// 자막을 켰을 때 재생을 시작하기 전에 더 기다릴 시간. 음성이 재생보다 20초 앞섰거나, 첫 음성부터 15초가 지나면 0이다 (PAR)
/// 4초 조각 5개가 19.96초인 방송이 있어(KBS) 0.5초까지는 찬 것으로 본다. 아니면 조각 하나를 더 기다린다
func holdLeft(since first: Double, ahead: Double) -> Double { ahead >= 19.5 ? 0 : max(0, min(15 - first, 20 - ahead)) }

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

/// PiP 프레임에 그릴 자막의 글자 크기. 화면에서 16pt보다 작아지지 않게 한다. window(창 높이)를 모르면 0이다 (LAP)
func pipFontSize(frame: Double, window: Double) -> Double { frame * (window > 0 ? max(0.07, 16 / window) : 0.09) }

/// 가로의 채널 목록 폭 (OVL-Q2). total은 화면에서 쓸 수 있는 폭이고 480 이상이다
func panelWidth(_ wish: Double, in total: Double) -> Double { min(max(wish, 240), total / 2) }

/// 보이는 폭에서 change만큼 바꾼 뒤 저장할 폭. 창을 줄이면 저장한 폭과 보이는 폭이 다르다. 보이는 폭이 그대로면 저장한 폭을 지킨다
func widened(_ saved: Double, by change: Double, in total: Double) -> Double {
    let now = panelWidth(saved, in: total), next = panelWidth(now + change, in: total)
    return next == now ? saved : next
}

/// video에서 왼쪽의 목록과 아래의 자판에 가리지 않은 곳. bottom은 자판의 위 끝이다 (OVL)
func uncovered(_ video: CGRect, left: Double, bottom: Double) -> CGRect {
    let x = max(video.minX, left)
    return CGRect(x: x, y: video.minY, width: max(0, video.maxX - x), height: max(0, min(video.maxY, bottom) - video.minY))
}

/// 끌기를 시작한 곳이 목록에 가리지 않은 영상의 왼쪽 절반인지 (BCS)
func isLeftDrag(startX: Double, free: CGRect, covered: Double) -> Bool {
    startX < (free.minX + covered + free.maxX) / 2
}

enum DragAction: Equatable {
    case list(show: Bool), swap(below: Bool), volume(change: Double), brightness(change: Double), none
}

/// 영상을 끌었다 놓았을 때 할 일 (OVL-Q3, BCS). speed는 놓을 때의 세로 속도(초당 pt)다.
/// 세로에서 빠르게 쓸면 1700 이상, 볼륨/밝기를 바꾸려고 끌면 700 정도까지 나왔다 (iPhone 16, iPad Pro 11형)
func dragAction(x: Double, y: Double, speed: Double, wide: Bool, left: Bool = false) -> DragAction {
    if abs(x) > abs(y) { return wide && abs(x) > 80 ? .list(show: x > 0) : .none }
    if !wide && abs(speed) > 1000 { return .swap(below: speed > 0) }
    let change = -y / 300
    return left ? .brightness(change: change) : .volume(change: change)
}

/// 자막이 말보다 얼마나 먼저 준비됐는지(초)
struct Leads {
    private(set) var values: [Double] = []
    private(set) var failed = 0  // 번역하지 못해 원문이 나온 자막. 제때로 치지 않는다 (PAR)

    mutating func add(_ lead: Double, translated: Bool = true) {
        if translated { values.append(lead) } else { failed += 1 }
    }

    /// late는 말이 이미 나왔는데 아직 번역하지 못한 문장 수. 빼고 세면 밀릴수록 비율이 좋아 보인다
    func onTime(late: Int) -> Double {
        let count = values.count + failed + late
        return count == 0 ? 0 : Double(values.filter { $0 >= 0 }.count) / Double(count)
    }

    func text(late: Int) -> String {
        values.isEmpty && failed == 0 && late == 0 ? "자막 없음"
            : String(format: "자막 %d개, 번역 실패 %d개, 밀림 %d개, 제때 %.1f%%, 여유 최소 %.1f / 중앙 %.1f초",
                     values.count, failed, late, onTime(late: late) * 100, values.min() ?? 0, median(values))
    }
}

func median(_ values: [Double]) -> Double {
    let sorted = values.sorted(), middle = sorted.count / 2
    if sorted.isEmpty { return 0 }
    return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
}
