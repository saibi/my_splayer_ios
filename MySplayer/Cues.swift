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

/// 자막이 말보다 얼마나 먼저 준비됐는지(초)
struct Leads {
    private(set) var values: [Double] = []

    mutating func add(_ lead: Double) { values.append(lead) }

    /// late는 말이 이미 나왔는데 아직 번역하지 못한 문장 수. 빼고 세면 밀릴수록 비율이 좋아 보인다
    func onTime(late: Int) -> Double {
        let count = values.count + late
        return count == 0 ? 0 : Double(values.filter { $0 >= 0 }.count) / Double(count)
    }

    func text(late: Int) -> String {
        values.isEmpty && late == 0 ? "자막 없음"
            : String(format: "자막 %d개, 밀림 %d개, 제때 %.1f%%, 여유 최소 %.1f / 중앙 %.1f초",
                     values.count, late, onTime(late: late) * 100, values.min() ?? 0, median(values))
    }
}

func median(_ values: [Double]) -> Double {
    let sorted = values.sorted(), middle = sorted.count / 2
    if sorted.isEmpty { return 0 }
    return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
}
