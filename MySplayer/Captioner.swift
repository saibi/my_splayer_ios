// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// 채널을 열어 재생하고, 자막을 켰으면 음성을 꺼내 인식하고 한국어로 옮겨 재생 시각에 맞춰 보여준다 (ATT, PAR).
// 방송 작업(job)은 채널을 닫거나 바꿀 때만 끝난다. 자막 작업(captionJob)은 실패하거나 꺼도 방송을 멈추지 않는다.
import AVFoundation
import CryptoKit
import Speech
import Translation
import UIKit

struct Failure: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

/// 주소에는 계정이 들어 있을 수 있어, 오류를 통째로 보여주거나 남기지 않고 주소가 없는 부분만 쓴다
func brief(_ error: any Error) -> String {
    if let failure = error as? Failure { return failure.text }
    let error = error as NSError
    let cause = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { " <- \($0.domain) \($0.code)" } ?? ""
    return "\(error.domain) \(error.code)\(cause)"
}

func languageName(_ identifier: String) -> String {
    let code = Locale(identifier: identifier).language.languageCode?.identifier ?? identifier
    return Locale(identifier: "ko").localizedString(forLanguageCode: code) ?? code
}

@MainActor
final class Captioner: ObservableObject {
    static let shared = Captioner()

    @Published private(set) var player = newPlayer()
    @Published private(set) var channel: Channel?  // 보는 채널. 목록에 없을 수도 있다
    @Published private(set) var caption = ""
    @Published private(set) var status = ""        // 재생 상태나 오류. 영상 가운데에 보여준다
    @Published private(set) var notice = ""        // 자막에 대한 안내. 영상 왼쪽 위에 보여준다
    @Published private(set) var failed = false     // 다시 연결하기를 그만뒀다
    @Published private(set) var captionsOn: Bool
    @Published private(set) var language = "ko-KR"         // 보는 채널의 방송 언어
    @Published private(set) var languages: [String] = []   // 고를 수 있는 언어 ("ja")
    @Published private(set) var translation: TranslationSession.Configuration?  // 번역 모델을 받을 때 화면의 translationTask가 본다
    var fullScreen = false
    /// PiP 창이 떠 있다. PiP.swift만 바꾼다. 그동안은 앱이 뒤에 있어도 보고 있는 것이다
    @Published var pip = false { didSet { if pip { returned() } else { left() } } }

    private var job: Task<Void, Never>?
    private var attempts = 0           // 이어서 실패한 횟수
    private var asked = false          // play()를 불렀다. 그 뒤에 멈추면 사용자가 멈춘 것이다
    private var paused = false
    private var stale = false          // 다음에 재생할 때 다시 연다
    private var captionsStale = false  // 자막 때문에 다시 열어야 한다. 자막을 끄면 없던 일이 된다
    private var ended: (any Error)?
    private var leftAt: ContinuousClock.Instant?
    private var returnedAt: ContinuousClock.Instant?
    private var noticeTimer: Task<Void, Never>?

    // 자막
    private var captionJob: Task<Void, Never>?
    private var captioning = false
    private var holding = false        // 자막이 준비될 때까지 재생을 미루는 중
    private var pull: Task<Void, Never>?
    private var firstAudio: ContinuousClock.Instant?
    private var pulledTo: Double?
    private var recognizedTo: Double?  // 여기까지는 인식이 끝났거나 확정하라고 했다
    private var cues: [Cue] = []
    private var untranslated: [Cue] = []

    // 모델 받기
    private var downloadJob: Task<Void, Never>?
    private var downloading: String?   // 받는 중인 언어
    private var refused: String?       // 받지 못한 언어. 다시 연결할 때마다 묻지 않는다
    private var prepared: Set<String> = []  // 앱 실행 중 준비가 끝난 번역 언어. LanguageAvailability 오판정 회피 (BCS)
    private var translatorReady: AsyncThrowingStream<Void, any Error>.Continuation?
    // 기본 방식은 iPad Pro(M1)에서 한 문장에 1~2초, 저지연은 0.1초 걸린다. 비교한 문장에서 번역 품질은 떨어지지 않았다
    private var configuration = TranslationSession.Configuration(target: korean, preferredStrategy: .lowLatency)
    private static let korean = Locale.Language(identifier: "ko")
    // 자막을 켤 때 실시간보다 30초 뒤에서 열어 음성을 앞서 받는다 (BCS: iPad에서 25~36초 앞섬, 재촉 0~3번)
    private static let captionLiveOffset = 30.0
    private static let captionBufferDuration = 40.0
    // 여유가 5초 밑으로 줄 때만 재촉한다 (BCS: 4초 기준 KBS 최소 여유 1.2초라 5초로 여유를 둠)
    private static let hurryLeadThreshold = 5.0

    // 측정. 채널을 열 때마다 새로 센다
    private var opened = ContinuousClock.now
    private(set) var playedAt: ContinuousClock.Instant?
    private(set) var playedFor = 0.0   // 실제로 재생한 시간
    private var restarts = 0, dropped = 0, stalls = 0, hurried = 0
    private var leads = Leads()
    private var translationTimes: [Double] = []

    private static func newPlayer(muted: Bool = false) -> AVPlayer {
        let player = AVPlayer()
        player.isMuted = muted
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible  // PiP용. PiP가 없으면 left()가 멈춘다
        player.actionAtItemEnd = .none  // 끝났을 때 멈추면 사용자가 멈춘 것과 구별되지 않는다
        // 켜 두면 iOS가 방송의 자막 트랙을 한국어로 번역해 띄우고, 우리 번역은 그 일에 밀려 몇 초씩 늦어진다
        player.appliesMediaSelectionCriteriaAutomatically = false
        return player
    }

    private init() {
        UserDefaults.standard.register(defaults: ["captionsOn": true])
        captionsOn = UserDefaults.standard.bool(forKey: "captionsOn")
        player.isMuted = UserDefaults.standard.bool(forKey: "muted")  // 시험용 앱 인수
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor (Captioner, Notification) -> Void) {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { if let self { action(self, note) } }
            }
        }
        func observeItem(_ name: Notification.Name, _ action: @escaping @MainActor (Captioner, Notification) -> Void) {
            observe(name) { me, note in
                if let item = note.object as? AVPlayerItem, item === me.player.currentItem { action(me, note) }
            }
        }
        observeItem(AVPlayerItem.playbackStalledNotification) { me, _ in
            me.stalls += 1
            me.log("재생 멈춤")
        }
        observeItem(AVPlayerItem.didPlayToEndTimeNotification) { me, _ in me.ended = Failure("방송이 끝났습니다") }
        observeItem(AVPlayerItem.failedToPlayToEndTimeNotification) { me, note in
            me.ended = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error ?? Failure("방송이 끊겼습니다")
        }
        observe(AVPlayer.rateDidChangeNotification) { me, note in
            if note.object as? AVPlayer === me.player { me.rateChanged(note) }
        }
        observe(UIApplication.didEnterBackgroundNotification) { me, _ in me.left() }
        observe(UIApplication.willEnterForegroundNotification) { me, _ in me.returned() }
        observe(UIApplication.didBecomeActiveNotification) { me, _ in me.returned() }  // 돌아오는 도중에 PiP가 닫혔을 때
    }

    func log(_ text: String) { print(String(format: "%6.1f ", seconds(since: opened)) + text) }

    private func seconds(since start: ContinuousClock.Instant) -> Double { (ContinuousClock.now - start) / .seconds(1) }

    private var inBackground: Bool { UIApplication.shared.applicationState == .background && !pip }

    /// seconds가 지나면 지운다. 없으면 상황이 바뀔 때까지 둔다
    private func show(_ text: String, for seconds: Double? = nil) {
        noticeTimer?.cancel()
        notice = text
        guard let seconds else { return }
        noticeTimer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { notice = "" }
        }
    }

    // MARK: 사용자의 조작

    func open(_ channel: Channel) {
        self.channel = channel
        refused = nil
        start()
    }

    /// 보던 채널을 처음부터 다시 연다
    func reconnect() {
        refused = nil
        start()
    }

    func stop() {
        channel = nil
        cancelDownload()
        start()
    }

    /// 이미 재생한 음성은 꺼낼 수 없어, 켜면 다시 연다. 끄면 재생은 그대로 둔다
    func setCaptions(_ on: Bool) {
        captionsOn = on
        UserDefaults.standard.set(on, forKey: "captionsOn")
        refused = nil
        show("")
        if on { return reload() }
        captionJob?.cancel()
        cancelDownload()
        captionsStale = false
        caption = ""
    }

    /// 이 채널의 언어를 직접 고른다. code는 languages에 있는 값이다
    func setLanguage(_ code: String) {
        guard let channel else { return }
        // 국가로 짐작한 것과 같은 언어면 지역까지 그대로 쓴다
        let guess = MySplayer.language(of: channel)
        let likely = Locale.Language(identifier: Locale.Language(identifier: code).maximalIdentifier)
        let chosen = Locale(identifier: guess).language.languageCode?.identifier == code ? guess
            : code + (likely.region.map { "-" + $0.identifier } ?? "")
        var saved = UserDefaults.standard.dictionary(forKey: "languages") ?? [:]
        saved[Self.hash(channel)] = chosen
        UserDefaults.standard.set(saved, forKey: "languages")
        if chosen == language { return }
        language = chosen
        refused = nil
        if captionsOn { reload() }
    }

    /// 주소에 계정이 있을 수 있어 원문을 남기지 않는다 (PAR-P-R9)
    private static func hash(_ channel: Channel) -> String {
        SHA256.hash(data: Data(channel.key.joined(separator: [0]))).map { String(format: "%02x", $0) }.joined()
    }

    private static func chosenLanguage(_ channel: Channel) -> String {
        UserDefaults.standard.string(forKey: "lang")  // 시험용 앱 인수
            ?? UserDefaults.standard.dictionary(forKey: "languages")?[hash(channel)] as? String ?? MySplayer.language(of: channel)
    }

    /// 멈춰 둔 채널은 멋대로 재생하지 않고, 다음에 재생할 때 연다
    private func reload() {
        guard channel != nil else { return }
        if paused || inBackground { captionsStale = true } else { start() }
    }

    private func rateChanged(_ note: Notification) {
        let reason = note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
        guard reason == .setRateCalled || reason == .audioSessionInterrupted, !inBackground else { return }
        paused = asked && player.rate == 0
        if player.rate != 0, stale || captionsStale { start() }
    }

    /// 앱을 나갔거나, 나가 있는 동안 PiP가 닫혔다. 멈추지 않으면 소리만 계속 난다
    private func left() {
        guard inBackground else { return }
        leftAt = .now
        player.pause()
    }

    private func returned() {
        guard let leftAt else { return }
        self.leftAt = nil
        returnedAt = .now
        guard channel != nil, !failed else { return }
        if seconds(since: leftAt) > 30 { stale = true }
        if paused { return }
        if stale || captionsStale { start() } else if asked { player.play() }
    }

    // MARK: 방송

    /// channel을 처음부터 연다. 없으면 보던 것을 끝낸다
    private func start() {
        (asked, paused, stale, captionsStale, failed) = (false, false, false, false, false)
        show("")
        status = channel == nil ? "" : "연결하는 중"
        caption = ""
        player.pause()  // 두면 다음 방송이 자막을 기다리지 않고 바로 재생된다
        player.replaceCurrentItem(with: nil)
        captionJob?.cancel()
        let before = job
        before?.cancel()
        opened = .now
        guard let channel else { return }
        language = Self.chosenLanguage(channel)
        if downloading != language { cancelDownload() }  // 앞 채널이 쓰던 언어다
        job = Task {
            await before?.value  // 앞 방송의 정리가 끝난 뒤에 시작한다
            if !Task.isCancelled { await keepPlaying(channel) }
        }
    }

    /// 끊기면 1초, 2초, 5초 뒤에 다시 연다. 30초 이상 재생했으면 횟수를 처음부터 센다
    private func keepPlaying(_ channel: Channel) async {
        attempts = 0
        (playedAt, playedFor) = (nil, 0)
        (restarts, dropped, stalls, hurried) = (0, 0, 0, 0)
        leads = Leads()
        translationTimes = []
        log("채널 열기, 자막 \(captionsOn ? language : "꺼짐")")
        while true {
            var reason = ""
            do {
                try await play(channel)
            } catch {
                reason = brief(error)
            }
            captionJob?.cancel()
            await captionJob?.value
            captionJob = nil
            if Task.isCancelled { return }
            caption = ""
            log("끊김: \(reason). \(summary)")
            let wasPaused = paused
            asked = false
            player.pause()
            player.replaceCurrentItem(with: nil)
            guard attempts < 3, !wasPaused else {
                status = wasPaused ? "멈춰 둔 동안 방송이 끊겼습니다" : "재생할 수 없습니다\n\(reason)"
                log(status)
                failed = true
                return
            }
            attempts += 1
            status = "다시 연결하는 중 (\(attempts)/3)"
            log(status)
            do {
                try await Task.sleep(for: .seconds([1, 2, 5][attempts - 1]))
                while inBackground { try await Task.sleep(for: .milliseconds(500)) }
            } catch { return }
        }
    }

    /// KBS는 토큰이 만료되므로 열 때마다 방송 주소를 새로 받는다. 받은 주소는 저장하거나 기록하지 않는다
    private func address(of channel: Channel) async throws -> URL {
        if channel.url.hasPrefix(kbsAPI + "/channel_code/") {
            let api = (UserDefaults.standard.string(forKey: "kbsURL") ?? kbsAPI) + channel.url.dropFirst(kbsAPI.count)
            guard let url = URL(string: api), let data = await MySplayer.download(url), let stream = kbsStream(data) else {
                try Task.checkCancellation()
                throw Failure("KBS 방송 주소를 받지 못했습니다")
            }
            return stream
        }
        guard let url = URL(string: channel.url), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else {
            throw Failure("http나 https 주소가 아닙니다")
        }
        return url
    }

    /// 한 번의 연결. 끊기거나 취소되면 오류를 던진다
    private func play(_ channel: Channel) async throws {
        ended = nil
        async let address = address(of: channel)
        var kit: Kit?
        if captionsOn {
            do {
                kit = try await prepare(language)
                try Task.checkCancellation()
                if kit == nil, captionsOn { download(language) }  // 준비하는 동안 껐을 수 있다
            } catch {
                try Task.checkCancellation()
                log("자막 준비 실패: \(brief(error))")
                if captionsOn { show(brief(error), for: 10) }
            }
        }
        var options: [String: Any] = [:]
        // 문서에 없는 키다. 안 되게 바뀌면 Referer가 필요한 채널만 열리지 않는다
        if !channel.referrer.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = ["Referer": channel.referrer] }
        if !channel.agent.isEmpty { options[AVURLAssetHTTPUserAgentKey] = channel.agent }
        let item = AVPlayerItem(asset: AVURLAsset(url: try await address, options: options))
        item.preferredForwardBufferDuration = 30
        try Task.checkCancellation()
        try? AVAudioSession.sharedInstance().setActive(true)
        if player.status == .failed { player = Self.newPlayer(muted: player.isMuted) }  // 실패한 재생기는 다시 쓸 수 없다

        holding = false
        if let kit, captionsOn {
            item.configuredTimeOffsetFromLive = CMTime(seconds: Self.captionLiveOffset, preferredTimescale: 1)
            item.automaticallyPreservesTimeOffsetFromLive = false
            item.preferredForwardBufferDuration = Self.captionBufferDuration
            holding = true
            startCaptions(kit, on: item)  // 플레이어에 넣기 전에 붙인다
        }
        player.replaceCurrentItem(with: item)
        if !holding { begin() }
        try await watch(item)
    }

    private func begin() {
        holding = false
        asked = true
        if !inBackground { player.play() }  // 여는 도중에 앱을 나갔거나 PiP를 닫았다. 돌아오면 returned()가 재생한다
    }

    /// 시간은 실제 시각이 아니라 돈 횟수로 센다. 앱을 나가 있던 동안은 돌지 않아서 세지 않는다
    private func watch(_ item: AVPlayerItem) async throws {
        var played = 0.0, waited = Waiting(), playing = false, nextSummary = 10.0
        while true {
            try await Task.sleep(for: .milliseconds(100))
            try Task.checkCancellation()  // 기다림이 끝난 뒤에 취소되면 던지지 않는다. 재생기는 이미 비었거나 다음 방송의 것이다
            if item.status == .failed { throw item.error ?? Failure("재생할 수 없는 방송입니다") }
            if player.status == .failed { throw player.error ?? Failure("재생기를 쓸 수 없습니다") }
            if let ended { throw ended }

            let now = player.currentTime().seconds
            if holding {
                if player.rate != 0 || !captioning || (holdLeft == 0 && !inBackground) {
                    begin()  // 사용자가 재생을 눌렀거나, 자막을 만들 수 없거나, 충분히 앞섰다
                } else if let pulledTo, item.status == .readyToPlay {
                    status = "자막 준비 중 \(Int(min(max(pulledTo - now, 0), 20)))/20초"
                }
            }
            let state = player.timeControlStatus
            if state == .playing {
                if !playing {
                    playing = true
                    if playedAt == nil { playedAt = .now }
                    log(String(format: "재생 시작. 연 때부터 %.1f초, 앞선 음성 %.1f초", seconds(since: opened), (pulledTo ?? now) - now))
                }
                played += 0.1
                playedFor += 0.1
                waited.reset()
                if played >= 30 { attempts = 0 }
            } else if !inBackground, item.status == .unknown || state == .waitingToPlayAtSpecifiedRate {
                let loaded = item.loadedTimeRanges.map(\.timeRangeValue.end.seconds).filter(\.isFinite).max() ?? 0
                let bytes = Double(item.accessLog()?.events.reduce(Int64(0)) { $0 + max(0, $1.numberOfBytesTransferred) } ?? 0)
                let pulled = pulledTo.flatMap { $0.isFinite ? $0 : nil } ?? 0
                waited.add(0.1, mark: [loaded, bytes, pulled])
                if waited.seconds >= 20 { throw Failure("20초 동안 방송을 받지 못했습니다") }
            }
            if !status.isEmpty, state == .playing || paused { status = "" }

            let text = captioning && captionsOn ? MySplayer.caption(cues, at: now) : ""
            if text != caption { caption = text }
            if played >= nextSummary {
                nextSummary += 10
                log(summary)
            }
        }
    }

    // MARK: 모델 준비

    /// 자막을 만드는 데 쓰는 것. 한국어 방송이면 session이 없다
    private struct Kit {
        let transcriber: SpeechTranscriber
        let analyzer: SpeechAnalyzer
        let format: AVAudioFormat
        let session: TranslationSession?
    }

    private static func source(_ language: String) -> Locale.Language? {
        let source = Locale(identifier: language).language
        return source.languageCode == .korean ? nil : source
    }

    private func translationStatus(_ source: Locale.Language) async -> LanguageAvailability.Status {
        await LanguageAvailability(preferredStrategy: .lowLatency).status(from: source, to: Self.korean)
    }

    private func recognizer(_ language: String) async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable else { throw Failure("이 기기에서는 자막을 만들 수 없습니다") }
        let unsupported = Failure("\(languageName(language)) 방송은 자막을 지원하지 않습니다")
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else { throw unsupported }
        if let source = Self.source(language), !prepared.contains(source.minimalIdentifier), await translationStatus(source) == .unsupported { throw unsupported }
        // 언어는 몇 개까지만 예약되고 설치를 요청하면 자동으로 예약된다. 꽉 찼으면 지금 쓰지 않는 것을 푼다 (PAR-P-R6)
        let reserved = await AssetInventory.reservedLocales
        if reserved.count >= AssetInventory.maximumReservedLocales, !reserved.contains(where: { $0.identifier == locale.identifier }),
           let old = reserved.first {
            log("인식 언어 예약을 풂: \(old.identifier) (\(reserved.count)개)")
            await AssetInventory.release(reservedLocale: old)
        }
        return SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    /// 자막을 만들 준비. 모델을 받아야 하면 nil
    private func prepare(_ language: String) async throws -> Kit? {
        let start = ContinuousClock.now
        let transcriber = try await recognizer(language), source = Self.source(language)
        if try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) != nil { return nil }
        if let source, !prepared.contains(source.minimalIdentifier), await translationStatus(source) != .installed { return nil }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Failure("인식기가 받는 음성 형식이 없습니다")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: format)
        log(String(format: "자막 준비 %.1f초", seconds(since: start)))
        // 화면의 translationTask가 주는 세션은 전체 화면에서 멈춘다
        let session = source.map { TranslationSession(installedSource: $0, target: Self.korean, preferredStrategy: .lowLatency) }
        return Kit(transcriber: transcriber, analyzer: analyzer, format: format, session: session)
    }

    private func cancelDownload() {
        downloadJob?.cancel()
        downloading = nil
        translation = nil
    }

    /// 자막 없이 재생하는 동안 모델을 받고, 다 받으면 다시 연다. 그 사이 채널을 닫거나 언어나 자막 설정을 바꿨으면 열지 않는다
    private func download(_ language: String) {
        if refused == language { return show("자막 모델을 받지 못했습니다", for: 10) }
        show("자막 모델 받는 중")
        if downloading == language { return }
        cancelDownload()
        downloading = language
        downloadJob = Task {
            var failure: (any Error)?
            for _ in 0..<2 {  // 앱을 켠 직후에 한 번 실패하고 다시 하면 된 적이 있다
                do {
                    try await install(language)
                    failure = nil
                    break
                } catch {
                    failure = error
                    if Task.isCancelled { return }
                    log("모델 받기 실패: \(brief(error))")
                    if error is CancellationError { break }  // 확인 창에서 취소했다
                }
            }
            if Task.isCancelled { return }
            downloading = nil
            guard captionsOn, self.language == language, channel != nil else { return }
            if failed { return show("") }  // 다시 연결하기를 그만둔 방송이다. 사용자가 다시 열면 자막도 나온다
            if failure == nil {
                log("모델을 다 받음")
                show("")
                reload()
            } else {
                refused = language
                show("자막 모델을 받지 못했습니다. 자막을 껐다 켜면 다시 받습니다", for: 10)
            }
        }
    }

    private func install(_ language: String) async throws {
        let transcriber = try await recognizer(language)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            log("인식 모델 받는 중")
            try await request.downloadAndInstall()
        }
        guard let source = Self.source(language), !prepared.contains(source.minimalIdentifier),
              await translationStatus(source) != .installed else { return }
        while fullScreen || UIApplication.shared.applicationState != .active {  // 전체 화면이나 앱 밖(PiP)에서는 확인 창이 뜨지 않는다
            show("앱 화면으로 돌아오면 자막 모델을 받습니다")
            try await Task.sleep(for: .milliseconds(500))
        }
        try Task.checkCancellation()
        show("자막 모델 받는 중")
        log("번역 모델 받는 중")
        let (ready, feed) = AsyncThrowingStream<Void, any Error>.makeStream()
        translatorReady = feed
        // 앞의 것과 값이 같으면 화면이 세션을 다시 주지 않는다. 늘 다른 값이 되게 앞의 것을 고쳐 쓴다
        configuration.source = source
        configuration.invalidate()
        translation = configuration
        for try await _ in ready { break }
        try Task.checkCancellation()
        prepared.insert(source.minimalIdentifier)
    }

    /// 화면의 translationTask가 부른다. 받아야 하면 시스템이 확인 창을 띄운다
    func installTranslation(with session: TranslationSession) async {
        guard let ready = translatorReady else { return }
        do {
            try await session.prepareTranslation()
            ready.yield()
        } catch {
            ready.finish(throwing: error)
        }
    }

    /// 고를 수 있는 언어. 인식할 수 있고, 한국어이거나 한국어로 번역되는 것
    func loadLanguages() async {
        var found: [String] = []
        for code in Set(await SpeechTranscriber.supportedLocales.compactMap { $0.language.languageCode?.identifier }) {
            guard let source = Self.source(code) else { found.append(code); continue }
            if await translationStatus(source) != .unsupported { found.append(code) }
        }
        languages = found.sorted { languageName($0).compare(languageName($1), locale: Locale(identifier: "ko")) == .orderedAscending }
    }

    // MARK: 자막 작업

    private func startCaptions(_ kit: Kit, on item: AVPlayerItem) {
        (firstAudio, pulledTo, recognizedTo) = (nil, nil, nil)
        (cues, untranslated) = ([], [])
        captioning = true
        let (input, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let (sentences, waiting) = AsyncStream<Cue>.makeStream()
        attach(to: item, format: kit.format, feed: feed)
        captionJob = Task {
            do {
                try await kit.analyzer.start(inputSequence: input)
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await self.receive(kit.transcriber, waiting: kit.session == nil ? nil : waiting) }
                    group.addTask { try await self.supervise(kit, item, feed) }
                    group.addTask { try await self.hurry(kit) }
                    if let session = kit.session { group.addTask { try await self.translate(sentences, with: session) } }
                    defer { group.cancelAll() }
                    try await group.next()  // 어느 쪽이든 끝나거나 실패하면 모두 끝낸다
                }
                try Task.checkCancellation()
                throw Failure("인식이 끝났습니다")
            } catch {
                if !Task.isCancelled {
                    log("자막 중단: \(brief(error))")
                    // 앱을 나갔다 오거나 멈춘 채 PiP를 켜면 짧은 동안이어도 인식기가 끝나 있을 때가 있다
                    if paused || inBackground || returnedAt.map({ seconds(since: $0) < 10 }) == true {
                        returnedAt = nil
                        reload()
                    } else {
                        show("자막을 만들 수 없습니다: \(brief(error))", for: 10)
                    }
                }
            }
            captioning = false  // 재생을 미루던 중이었으면 watch가 바로 재생한다
            pull?.cancel()
            detach(from: item)
            await kit.analyzer.cancelAndFinishNow()
        }
    }

    /// 음성 출력만 뗀다. PiP의 비디오 출력까지 떼면 그림이 멈춘다
    private func detach(from item: AVPlayerItem) {
        for output in item.outputs where output is AVPlayerItemSampleBufferOutput { item.remove(output) }
    }

    private func attach(to item: AVPlayerItem, format: AVAudioFormat, feed: AsyncStream<AnalyzerInput>.Continuation) {
        let configuration = AVPlayerItemSampleBufferOutputAudioConfiguration()
        configuration.requestedAudioFormat = format.formatDescription
        let output = AVPlayerItemSampleBufferOutput(configuration: configuration)
        detach(from: item)
        item.add(output)
        pull?.cancel()
        pull = Task {
            var converter: AVAudioConverter?
            while !Task.isCancelled, let next = await output.nextSampleBuffer() {
                if Task.isCancelled { return }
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
                    dropped += 1  // 계속 실패하면 pulledTo가 없어 supervise가 "음성 없음"으로 끝낸다
                    continue
                }
                if firstAudio == nil {
                    firstAudio = .now
                    recognizedTo = start.seconds
                    log("첫 음성 \(buffer.format.sampleRate)Hz \(buffer.format.channelCount)채널")
                }
                pulledTo = start.seconds + length
                feed.yield(AnalyzerInput(buffer: ready, bufferStartTime: start))
            }
        }
    }

    private func receive(_ transcriber: SpeechTranscriber, waiting: AsyncStream<Cue>.Continuation?) async throws {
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
                    deliver(cue)
                }
            }
        }
    }

    /// 음성이 오는지 본다. hurry와 나눈 것은, 음성이 끊기면 finalize가 돌아오지 않기 때문이다
    private func supervise(_ kit: Kit, _ item: AVPlayerItem, _ feed: AsyncStream<AnalyzerInput>.Continuation) async throws {
        var silent = 0.0, passed = 0.0, reattached = false
        while true {
            try await Task.sleep(for: .milliseconds(200))
            if let pulledTo {
                // 재생이 꺼낸 음성을 지나쳤으면 출력이 끊긴 것이다. 재생 중에는 다시 붙여도 음성이 오지 않아 다시 연다
                passed = pulledTo < player.currentTime().seconds ? passed + 0.2 : 0
                if passed > 10 {
                    log("음성이 끊겨 방송을 다시 엶")
                    reload()
                    return
                }
                continue
            }
            silent += 0.2
            if silent > 20, !reattached, item.status == .readyToPlay {
                log("20초 동안 음성이 없어 출력을 다시 붙임")
                attach(to: item, format: kit.format, feed: feed)
                reattached = true
            }
            if silent > 45 { throw Failure("음성 없음") }
        }
    }

    /// 인식을 재촉한다. 인식기는 음성을 25초까지 모았다가 확정한다.
    /// 재생이 따라잡을 것 같을 때만 재촉한다. 늘 재촉하면 문장이 끊겨 번역이 나빠진다
    private func hurry(_ kit: Kit) async throws {
        while true {
            try await Task.sleep(for: .milliseconds(200))
            guard let pulledTo, let from = recognizedTo, pulledTo - from >= 4, lead(at: from) < Self.hurryLeadThreshold else { continue }
            recognizedTo = pulledTo
            hurried += 1
            // 도는 동안 취소되면 결과를 읽는 쪽이 먼저 끝나 finalize가 돌아오지 않는다. 그러면 다음 방송도 열리지 않는다
            try await withTaskCancellationHandler {
                try await kit.analyzer.finalize(through: CMTime(seconds: pulledTo, preferredTimescale: 16000))
            } onCancel: {
                Task { await kit.analyzer.cancelAndFinishNow() }
            }
        }
    }

    private func translate(_ sentences: AsyncStream<Cue>, with session: TranslationSession) async throws {
        for await cue in sentences {
            let start = ContinuousClock.now
            do {
                let text = try await session.translate(cue.text).targetText
                try Task.checkCancellation()
                translationTimes.append(seconds(since: start))
                deliver(Cue(start: cue.start, end: cue.end, text: text), original: cue.text)
            } catch {
                try Task.checkCancellation()
                log("번역 실패: \(brief(error))")
                deliver(cue, original: cue.text, translated: false)
            }
        }
    }

    /// 재생을 시작할 때까지 더 기다릴 시간. 첫 음성이 오기 전에는 알 수 없다
    private var holdLeft: Double {
        guard let firstAudio, let pulledTo else { return .infinity }
        let ready = player.currentItem?.status == .readyToPlay  // 그 전에는 재생 위치가 0이라 많이 앞선 것처럼 보인다
        return MySplayer.holdLeft(since: seconds(since: firstAudio), ahead: ready ? pulledTo - player.currentTime().seconds : 0)
    }

    /// 방송 시각 time의 말이 나올 때까지 남은 시간. 재생 전이면 재생을 시작할 때까지 기다리는 시간도 넣는다
    private func lead(at time: Double) -> Double {
        time - player.currentTime().seconds + (holding ? holdLeft : 0)
    }

    private func deliver(_ cue: Cue, original: String? = nil, translated: Bool = true) {
        untranslated.removeAll { $0.start == cue.start }
        let now = player.currentTime().seconds
        cues.removeAll { $0.end < now - 60 }
        for part in split(cue) {
            leads.add(lead(at: part.start), translated: translated)
            cues.append(part)
        }
        log(String(format: "[%.1f-%.1f] 여유 %.1f | ", cue.start, cue.end, lead(at: cue.start)) + cue.text + (original.map { " <- " + $0 } ?? ""))
    }

    var summary: String {
        let now = player.currentTime().seconds
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let heat = ["보통", "약간", "심함", "위험"][min(ProcessInfo.processInfo.thermalState.rawValue, 3)]
        return String(format: "재생 %.1f, 앞선 음성 %.1f초, ", now, (pulledTo ?? now) - now)
            + leads.text(late: untranslated.filter { lead(at: $0.start) < 0 }.count)
            + String(format: ", 번역 중앙 %.2f / 최대 %.2f초", median(translationTimes), translationTimes.max() ?? 0)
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