// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// 방송 하나를 열어 음성을 꺼내고, 인식하고, 한국어로 옮겨 재생 시각에 맞춰 보여준다. 단계마다 걸린 시간을 기록한다 (ATT).
import AVFoundation
import Speech
import Translation
import UIKit

struct Failure: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

/// 주소에는 계정이 들어 있을 수 있어, 오류를 통째로 남기지 않고 주소가 없는 부분만 남긴다
func brief(_ error: any Error) -> String {
    if let failure = error as? Failure { return failure.text }
    let error = error as NSError
    let cause = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { " <- \($0.domain) \($0.code)" } ?? ""
    return "\(error.domain) \(error.code)\(cause)"
}

@MainActor
final class Captioner: ObservableObject {
    @Published private(set) var lines: [String] = []
    @Published private(set) var caption = ""
    @Published private(set) var running = false {
        didSet { UIApplication.shared.isIdleTimerDisabled = running }  // 보는 동안에는 화면이 꺼지지 않게
    }
    @Published private(set) var translation: TranslationSession.Configuration?  // 화면의 translationTask가 보고 세션을 준다

    let player = AVPlayer()
    private var job: Task<Void, Never>?
    private var pull: Task<Void, Never>?

    // 방송 하나를 여는 동안의 값
    private var opened = ContinuousClock.now
    private var playAt: ContinuousClock.Instant?  // 첫 음성이 온 뒤 정한다
    private var pulledTo: Double?
    private var recognizedTo: Double?     // 여기까지는 인식이 끝났거나 확정하라고 했다
    private var restarts = 0, dropped = 0, stalls = 0, failures = 0, hurried = 0
    private var cues: [Cue] = []
    private var leads = Leads()
    private var translationTimes: [Double] = []
    // 기본 방식은 iPad Pro(M1)에서 한 문장에 1~2초, 저지연은 0.1초 걸린다. 비교한 문장에서 번역 품질은 떨어지지 않았다
    private var configuration = TranslationSession.Configuration(target: Locale.Language(identifier: "ko"), preferredStrategy: .lowLatency)
    private var untranslated: [Cue] = []
    private var number = 0  // 방송마다 는다. 앞 방송의 늦은 번역을 버리는 데 쓴다
    private var waiting: AsyncStream<Cue>.Continuation?          // 번역할 문장을 넣는 곳. 한국어 방송이면 없다
    private var sentencesToTranslate: AsyncStream<Cue>?
    private var translatorReady: AsyncThrowingStream<Void, any Error>.Continuation?

    init() {
        // 켜 두면 iOS가 방송의 자막 트랙을 한국어로 번역해 띄우고, 우리 번역은 그 일에 밀려 몇 초씩 늦어진다
        player.appliesMediaSelectionCriteriaAutomatically = false
        NotificationCenter.default.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stalls += 1
                self?.log("재생 멈춤")
            }
        }
    }

    func log(_ text: String) {
        let line = String(format: "%6.1f ", seconds(since: opened)) + text
        print(line)
        lines = (lines + [line]).suffix(200)
    }

    private func seconds(since start: ContinuousClock.Instant) -> Double { (ContinuousClock.now - start) / .seconds(1) }

    // MARK: 시작과 끝

    /// limit초 뒤에 끝낸다. 없으면 stop을 부를 때까지 한다
    func start(_ address: String, language: String, delay: Double, limit: Double?, done: @escaping () -> Void = {}) {
        let before = job
        before?.cancel()
        running = true
        job = Task {
            await before?.value  // 앞 방송의 정리가 끝난 뒤에 시작한다
            reset()
            do {
                try await run(address, language: language, delay: delay, limit: limit)
            } catch is CancellationError {
            } catch {
                log("실패: \(brief(error))")
            }
            log("끝. \(summary)")
            pull?.cancel()
            player.replaceCurrentItem(with: nil)
            waiting?.finish()
            (translatorReady, sentencesToTranslate, waiting) = (nil, nil, nil)
            translation = nil
            caption = ""
            if !Task.isCancelled {
                running = false
                done()
            }
        }
    }

    func stop() {
        job?.cancel()
        running = false
    }

    private func reset() {
        opened = .now
        playAt = nil
        pulledTo = nil
        recognizedTo = nil
        (restarts, dropped, stalls, failures, hurried) = (0, 0, 0, 0, 0)
        number += 1
        cues = []
        untranslated = []
        leads = Leads()
        translationTimes = []
        lines = []
    }

    private func run(_ address: String, language: String, delay: Double, limit: Double?) async throws {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host() != nil else { throw Failure("http나 https 주소가 아닙니다") }
        let device = UIDevice.current
        log("\(device.model) \(device.systemName) \(device.systemVersion), 언어 \(language)")

        let (transcriber, format) = try await prepareSpeech(language)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: format)
        if !language.hasPrefix("ko") { try await prepareTranslation(language) }

        try AVAudioSession.sharedInstance().setCategory(.playback)
        try AVAudioSession.sharedInstance().setActive(true)
        opened = .now
        log("방송 열기")
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 30
        let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
        attach(to: item, format: format, feed: feed)  // 플레이어에 넣기 전에 붙인다
        player.replaceCurrentItem(with: item)
        try await analyzer.start(inputSequence: input)

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await self.receive(transcriber) }
                group.addTask { try await self.hurry(analyzer) }
                group.addTask { try await self.watch(item, format: format, feed: feed, delay: delay, limit: limit) }
                try await group.next()  // watch가 끝나거나 어느 쪽이든 실패하면 모두 끝낸다
                group.cancelAll()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        await analyzer.cancelAndFinishNow()
    }

    // MARK: 모델 준비

    private func prepareSpeech(_ language: String) async throws -> (SpeechTranscriber, AVAudioFormat) {
        guard SpeechTranscriber.isAvailable else { throw Failure("이 기기에서는 SpeechTranscriber를 쓸 수 없습니다") }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
            throw Failure("인식을 지원하지 않는 언어입니다: \(language)")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        let start = ContinuousClock.now
        log("인식 모델 상태: \(await AssetInventory.status(forModules: [transcriber]))")
        // 상태가 installed가 아니어도 동작한 적이 있어, 상태로 막지 않는다
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            log("인식 모델 받는 중")
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Failure("인식기가 받는 음성 형식이 없습니다")
        }
        log(String(format: "인식 준비 %.1f초, %.0fHz %d채널", seconds(since: start), format.sampleRate, format.channelCount))
        return (transcriber, format)
    }

    private func prepareTranslation(_ language: String) async throws {
        let start = ContinuousClock.now
        log("번역 모델 준비 중 (확인 창이 뜨면 받아 주세요)")
        let (ready, readyFeed) = AsyncThrowingStream<Void, any Error>.makeStream()
        let (stream, feed) = AsyncStream<Cue>.makeStream()
        (translatorReady, sentencesToTranslate, waiting) = (readyFeed, stream, feed)
        // 앞 방송과 값이 같으면 화면이 세션을 다시 주지 않는다. 늘 다른 값이 되게 앞의 것을 고쳐 쓴다
        configuration.source = Locale(identifier: language).language
        configuration.invalidate()
        translation = configuration
        for try await _ in ready { break }
        try Task.checkCancellation()
        log(String(format: "번역 준비 %.1f초", seconds(since: start)))
    }

    /// 화면의 translationTask가 부른다. 세션은 이 함수가 도는 동안만 쓸 수 있다
    func translate(with session: TranslationSession) async {
        guard let ready = translatorReady, let stream = sentencesToTranslate else { return }
        let number = number
        do {
            try await session.prepareTranslation()
            ready.yield()
        } catch {
            return ready.finish(throwing: error)
        }
        for await cue in stream {
            let start = ContinuousClock.now
            do {
                let text = try await session.translate(cue.text).targetText
                if number != self.number || Task.isCancelled { return }
                translationTimes.append(seconds(since: start))
                deliver(Cue(start: cue.start, end: cue.end, text: text), original: cue.text)
            } catch {
                if number != self.number || Task.isCancelled { return }
                failures += 1
                log("번역 실패: \(brief(error))")
                deliver(cue, original: cue.text)
            }
        }
    }

    // MARK: 음성 꺼내기

    private func attach(to item: AVPlayerItem, format: AVAudioFormat, feed: AsyncStream<AnalyzerInput>.Continuation) {
        let configuration = AVPlayerItemSampleBufferOutputAudioConfiguration()
        configuration.requestedAudioFormat = format.formatDescription
        let output = AVPlayerItemSampleBufferOutput(configuration: configuration)
        item.outputs.forEach(item.remove)
        item.add(output)
        pull?.cancel()
        pull = Task {
            var converter: AVAudioConverter?
            while !Task.isCancelled, let next = await output.nextSampleBuffer() {
                if next.sequenceWasRestarted {
                    restarts += 1
                    log(String(format: "음성이 %.1f초에서 다시 시작", next.sampleBuffer.outputPresentationTimeStamp.seconds))
                }
                guard let buffer = pcm(next.sampleBuffer) else { continue }
                let start = next.sampleBuffer.outputPresentationTimeStamp
                let length = Double(buffer.frameLength) / buffer.format.sampleRate
                // 인식기는 앞으로 가는 시각만 받는다
                if let pulledTo, start.seconds < pulledTo - 0.01 {
                    dropped += 1
                    continue
                }
                guard let ready = buffer.format == format ? buffer : convert(buffer, to: format, with: &converter) else {
                    dropped += 1  // 계속 실패하면 pulledTo가 없어 watch가 "음성 없음"으로 끝낸다
                    continue
                }
                if pulledTo == nil {
                    recognizedTo = start.seconds
                    log("첫 음성 \(buffer.format.sampleRate)Hz \(buffer.format.channelCount)채널")
                }
                pulledTo = start.seconds + length
                feed.yield(AnalyzerInput(buffer: ready, bufferStartTime: start))
            }
        }
    }

    // MARK: 인식

    private func receive(_ transcriber: SpeechTranscriber) async throws {
        for try await result in transcriber.results {
            recognizedTo = max(recognizedTo ?? 0, result.range.end.seconds)
            var words: [Word] = []
            for run in result.text.runs {
                let text = String(result.text[run.range].characters)
                if let range = run.audioTimeRange {
                    words.append(Word(text: text, start: range.start.seconds, end: range.end.seconds))
                } else if !words.isEmpty {
                    words[words.count - 1].text += text  // 시각이 없는 빈칸이나 부호
                }
            }
            for cue in sentences(words) {
                if let waiting {
                    untranslated.append(cue)
                    waiting.yield(cue)
                } else {
                    deliver(cue, original: nil)
                }
            }
        }
    }

    /// 인식기는 음성을 25초까지 모았다가 확정한다. 재생이 따라잡을 것 같을 때만 재촉한다. 늘 재촉하면 문장이 끊겨 번역이 나빠진다
    private func hurry(_ analyzer: SpeechAnalyzer) async throws {
        while true {
            try await Task.sleep(for: .milliseconds(200))
            guard playAt != nil, let pulledTo, let from = recognizedTo, pulledTo - from >= 4, lead(at: from) < 8 else { continue }
            recognizedTo = pulledTo
            hurried += 1
            try await analyzer.finalize(through: CMTime(seconds: pulledTo, preferredTimescale: 16000))
        }
    }

    /// 방송 시각 time의 말이 나올 때까지 남은 시간. 재생 전이면 재생을 시작할 때까지 기다리는 시간도 넣는다
    private func lead(at time: Double) -> Double {
        time - player.currentTime().seconds + (playAt.map { max(0, -seconds(since: $0)) } ?? 0)
    }

    private func deliver(_ cue: Cue, original: String?) {
        untranslated.removeAll { $0.start == cue.start }
        let now = player.currentTime().seconds
        cues.removeAll { $0.end < now - 60 }  // 조금 되감아 볼 만큼만 남긴다
        for part in split(cue) {
            leads.add(lead(at: part.start))
            cues.append(part)
        }
        log(String(format: "[%.1f-%.1f] 여유 %.1f | ", cue.start, cue.end, lead(at: cue.start)) + cue.text + (original.map { " <- " + $0 } ?? ""))
    }

    // MARK: 재생

    private func watch(_ item: AVPlayerItem, format: AVAudioFormat, feed: AsyncStream<AnalyzerInput>.Continuation,
                       delay: Double, limit: Double?) async throws {
        var reattached = false, started = false, nextSummary = 10.0
        while true {
            try await Task.sleep(for: .milliseconds(100))
            let elapsed = seconds(since: opened)
            if item.status == .failed { throw item.error ?? Failure("재생할 수 없는 방송입니다") }
            if pulledTo == nil {
                if elapsed > 20, !reattached, item.status == .readyToPlay {
                    log("20초 동안 음성이 없어 출력을 다시 붙임")
                    attach(to: item, format: format, feed: feed)
                    reattached = true
                }
                if elapsed > 45 { throw Failure("음성 없음 (재생 상태 \(item.status.rawValue), 다시 붙임 \(reattached))") }
            } else if playAt == nil {
                playAt = .now + .seconds(delay)
            }
            if let playAt, !started, seconds(since: playAt) >= 0 {
                started = true  // 그 뒤에 사용자가 멈추면 그대로 둔다
                player.play()
            }

            let now = player.currentTime().seconds
            let text = MySplayer.caption(cues, at: now)
            if text != caption { caption = text }
            if elapsed >= nextSummary {
                nextSummary += 10
                log(summary)
            }
            if let limit, elapsed >= limit { return }
        }
    }

    private var summary: String {
        let now = player.currentTime().seconds
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let heat = ["보통", "약간", "심함", "위험"][min(ProcessInfo.processInfo.thermalState.rawValue, 3)]
        return String(format: "재생 %.1f, 앞선 음성 %.1f초, ", now, (pulledTo ?? now) - now)
            + leads.text(late: untranslated.filter { lead(at: $0.start) < 0 }.count)
            + String(format: ", 번역 중앙 %.2f / 최대 %.2f초, 실패 %d", median(translationTimes), translationTimes.max() ?? 0, failures)
            + ", 재촉 \(hurried), 멈춤 \(stalls), 다시 시작 \(restarts), 버림 \(dropped), 최대 메모리 \(usage.ru_maxrss / 1_000_000)MB, 발열 \(heat)"
    }
}

/// 샘플이 없는 표시용 버퍼면 nil
private func pcm(_ sample: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>) -> AVAudioPCMBuffer? {
    sample.withUnsafeSampleBuffer { sample -> AVAudioPCMBuffer? in
        let count = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard count > 0, let description = sample.formatDescription,
              let format = AVAudioFormat(formatDescription: description),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
        buffer.frameLength = count
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}

private func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat, with converter: inout AVAudioConverter?) -> AVAudioPCMBuffer? {
    if converter?.inputFormat != buffer.format {
        converter = AVAudioConverter(from: buffer.format, to: format)
        converter?.primeMethod = .none  // 시각이 밀리지 않게
    }
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 16
    guard let converter, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
    var used = false
    let status = converter.convert(to: output, error: nil) { _, status in
        status.pointee = used ? .noDataNow : .haveData
        defer { used = true }
        return used ? nil : buffer
    }
    return status == .error || output.frameLength == 0 ? nil : output
}
