// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// 채널 목록과 즐겨찾기의 상태. Mac에서도 시험한다 (tests/test_library.swift) (PAR).
import SwiftUI

@MainActor
final class Library: ObservableObject {
    static let shared = Library()

    @Published private(set) var channels: [Channel] = []
    @Published private(set) var notice = ""  // 목록이 비어 있는 이유
    @Published private(set) var country: Country
    @Published var search = ""
    @Published private(set) var favorites: [Channel]
    @Published var full = false  // 즐겨찾기가 꽉 차서 넣지 못했다
    @Published private(set) var showingFavorites: Bool
    @Published private(set) var ownList: Bool  // 국가 목록 대신 내 m3u 파일을 열었다
    private let defaults: UserDefaults
    private let ownFile, caches: URL
    private var request = 0  // 마지막에 고른 목록만 보여준다. 파일은 iCloud에서 받느라 나중에 고른 것보다 늦을 수 있다
    private var fetching: Task<Void, Never>?

    /// 시험할 때만 다른 곳에 저장한다 (tests/test_library.swift)
    init(defaults: UserDefaults = .standard, support: URL = .applicationSupportDirectory,
         caches: URL = .cachesDirectory.appending(path: "my_splayer")) {
        self.defaults = defaults
        self.caches = caches
        ownFile = support.appending(path: "own.m3u")
        let code = defaults.string(forKey: "country")
        country = countries.first { $0.id == code } ?? countries.first { $0.id == "KR" }!
        favorites = parsePlaylist(defaults.string(forKey: "favorites") ?? "")
        showingFavorites = defaults.bool(forKey: "showFavorites")
        ownList = defaults.bool(forKey: "ownList")
    }

    private func begin() -> Int {
        fetching?.cancel()
        request += 1
        return request
    }

    /// 화면에 보이는 목록
    var shown: [Channel] { showingFavorites ? favorites : channels }
    var shownNotice: String { showingFavorites ? "즐겨찾기가 없습니다\n채널을 길게 눌러 추가하세요" : notice }

    func showFavorites(_ on: Bool) {
        showingFavorites = on
        defaults.set(on, forKey: "showFavorites")
        search = ""
    }

    /// 즐겨찾기를 바꾸는 유일한 곳
    private func save(_ list: [Channel]) {
        let text = playlistText(list)
        guard text.utf8.count <= favoritesLimit else { return full = true }
        favorites = list
        defaults.set(text, forKey: "favorites")
    }

    func toggleFavorite(_ channel: Channel) { save(toggled(favorites, channel)) }

    func removeFavorites(_ ids: Set<Int>) { save(favorites.filter { !ids.contains($0.id) }) }

    func moveFavorites(from: IndexSet, to: Int) {
        var list = favorites
        list.move(fromOffsets: from, toOffset: to)
        save(list)
    }

    /// readRestore가 준 것 중 하나로 바꾼다
    func restoreFavorites(_ list: [Channel]) { save(list) }

    /// 고른 파일을 앱 안에 복사해 두고 연다. 고른 파일은 위치를 기억해도 다음에 다시 열 수 있다는 보장이 없다
    func openFile(_ picked: URL) async throws {
        let mine = begin()
        let (data, list) = try await Task.detached {
            let data = try readPicked(picked)
            return (data, try readBackup(data))
        }.value
        guard mine == request else { return }
        try FileManager.default.createDirectory(at: ownFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: ownFile, options: .atomic)
        setOwnList(true)
        showFavorites(false)
        show(list, ifEmpty: "")
    }

    private func setOwnList(_ own: Bool) {
        ownList = own
        defaults.set(own, forKey: "ownList")
    }

    private func show(_ list: [Channel], ifEmpty notice: String) {
        channels = list
        self.notice = list.isEmpty ? notice : ""
    }

    func choose(_ chosen: Country) {
        country = chosen
        defaults.set(chosen.id, forKey: "country")
        setOwnList(false)
        showFavorites(false)
        show([], ifEmpty: "채널 목록을 받는 중")
        Task { await load() }
    }

    /// 마지막에 고른 국가의 목록이나 내 m3u 파일
    func load() async {
        let mine = begin(), file = ownFile
        guard ownList else {
            try? FileManager.default.removeItem(at: file)  // 앱 안의 복사본이다. 못 지웠으면 다음에 다시 지운다
            return await loadCountry()
        }
        let list = await Task.detached { (try? readBackup(Data(contentsOf: file))) ?? [] }.value
        if mine == request { show(list, ifEmpty: "파일을 열 수 없습니다\n파일을 다시 고르거나 국가를 고르세요") }
    }

    /// 고른 국가의 iptv-org 채널 목록. 한국과 전체면 KBS를 앞에 붙인다. 받지 못하면 마지막에 받은 것을 쓴다
    private func loadCountry() async {
        if channels.isEmpty { show([], ifEmpty: "채널 목록을 받는 중") }
        let country = country, folder = caches
        let kbsAddress = defaults.string(forKey: "kbsURL") ?? kbsAPI
        let address = defaults.string(forKey: "listURL") ?? listAddress(country.id)
        let task = Task {
            async let kbs = hasKBS(country.id)
                ? await fetchList(kbsAddress, saved: folder.appending(path: "kbs.json"), parse: parseKBS) : []
            let others = await fetchList(address, saved: folder.appending(path: "\(country.id.lowercased()).m3u"))
            let list = numbered(await kbs + others)
            guard !Task.isCancelled else { return }
            show(list, ifEmpty: "\(country.name) 채널 목록을 받지 못했습니다\n인터넷 연결을 확인하세요")
        }
        fetching = task
        await task.value
    }
}

/// 파일 창에서 고른 파일. iCloud에서 아직 받지 않은 것은 coordinate가 받을 때까지 기다리므로 화면 밖에서 부른다
nonisolated func readPicked(_ url: URL) throws -> Data {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var failure: NSError?
    var result = Result<Data, any Error>.failure(CocoaError(.fileReadUnknown))
    NSFileCoordinator().coordinate(readingItemAt: url, error: &failure) { url in
        result = Result {
            let data = try FileHandle(forReadingFrom: url).read(upToCount: playlistLimit + 1) ?? Data()
            if data.count > playlistLimit { throw Refused(errorDescription: "10MB보다 큰 파일은 열 수 없습니다.") }
            return data
        }
    }
    if let failure { throw failure }
    return try result.get()
}
