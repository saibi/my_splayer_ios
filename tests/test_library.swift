// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// Library.swift의 자체 검증. 네트워크 없이 임시 폴더에서 돈다. 실행 방법은 AGENTS.md (PAR)
import Foundation

@main
struct Check {
    @MainActor
    static func main() async {
        let folder = URL.temporaryDirectory.appending(path: "my_splayer-library-\(getpid())")
        let defaults = UserDefaults(suiteName: folder.appending(path: "defaults").path)!  // 경로를 주면 거기에 저장한다
        defer { try? FileManager.default.removeItem(at: folder) }
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for key in ["kbsURL", "listURL"] { defaults.set("https://127.0.0.1:1/", forKey: key) }  // 바로 거절되는 주소
        /// 앱을 다시 켠 것
        func relaunch() -> Library { Library(defaults: defaults, support: folder, caches: folder.appending(path: "caches")) }
        func names(_ list: [Channel]) -> String { list.map(\.name).joined() }
        func list(_ names: String) -> Data {
            Data(names.map { "#EXTINF:-1,\($0)\nhttps://example.com/\($0)\n" }.joined().utf8)
        }
        func save(_ name: String, _ data: Data) -> URL {
            let url = folder.appending(path: name)
            try! data.write(to: url)
            return url
        }

        // 즐겨찾기: 바꿀 때마다 다시 켜도 그대로다
        var library = relaunch()
        precondition(library.favorites.isEmpty && !library.showingFavorites && !library.ownList && library.country.id == "KR")
        for channel in parsePlaylist("https://a.com/1\nhttps://b.com/1\nhttps://c.com/1\nhttps://d.com/1") { library.toggleFavorite(channel) }
        library.moveFavorites(from: [3], to: 0)
        precondition(names(library.favorites) == "d.coma.comb.comc.com" && names(relaunch().favorites) == names(library.favorites))
        library.removeFavorites(Set(library.favorites.filter { ["a.com", "c.com"].contains($0.name) }.map(\.id)))
        precondition(names(library.favorites) == "d.comb.com" && names(relaunch().favorites) == "d.comb.com")
        library.toggleFavorite(library.favorites[0])
        library.showFavorites(true)
        library = relaunch()
        precondition(names(library.favorites) == "b.com" && library.showingFavorites)

        // 너무 크면 넣지 않고 지금 것을 지킨다. 저장한 즐겨찾기의 백업은 언제나 다시 읽힌다 (PAR-S2-R2)
        let long = Channel(id: 0, name: "x", url: "https://example.com/" + String(repeating: "x", count: favoritesLimit))
        library.toggleFavorite(long)
        precondition(library.full && names(library.favorites) == "b.com" && names(relaunch().favorites) == "b.com")
        precondition((try? readRestore(Data(long.url.utf8), into: library.favorites)) == nil)
        precondition(favoritesLimit + 100 < playlistLimit)
        let restored = try! readRestore(list("AB") + Data("https://b.com/1".utf8), into: library.favorites)
        precondition(names(restored.list) == "ABb.com" && names(restored.combined) == "b.comAB")

        // 내 파일: 다음 실행에도 열리고, 잘못된 파일은 지금 것을 바꾸지 않고, 국가를 고르면 돌아간다
        let copy = folder.appending(path: "own.m3u")
        try! await library.openFile(save("a.m3u", list("AB")))
        precondition(names(library.shown) == "AB" && library.ownList)
        for bad in [Data([0xBC, 0xAD]), Data("#EXT-X-TARGETDURATION:6\nhttps://example.com/1.ts".utf8), Data(count: playlistLimit + 1)] {
            let url = save("bad.m3u", bad)
            let opened: Void? = try? await library.openFile(url)
            precondition(opened == nil)
        }
        precondition(names(library.shown) == "AB" && (try! Data(contentsOf: copy)) == list("AB"))
        library = relaunch()
        await library.load()
        precondition(names(library.shown) == "AB")

        // 늦게 끝난 앞의 파일이 나중에 고른 것을 덮어쓰지 않는다 (PAR-S2-R3). 이름 있는 파이프는 쓸 때까지 읽기가 기다린다
        let slow = folder.appending(path: "slow.m3u")
        for last in ["file", "country"] {
            precondition(mkfifo(slow.path, 0o600) == 0)
            let opening = Task { try await library.openFile(slow) }
            try! await Task.sleep(for: .milliseconds(200))
            if last == "file" { try! await library.openFile(save("c.m3u", list("C"))) } else { library.choose(findCountries("JP")[0]) }
            let late = list("Z")
            await Task.detached {
                let pipe = try! FileHandle(forWritingTo: slow)
                try! pipe.write(contentsOf: late)
                try! await Task.sleep(for: .milliseconds(200))  // 바로 닫으면 읽는 쪽이 열린 것을 모르고 계속 기다린다
                try! pipe.close()
            }.value
            try! await opening.value
            precondition(last == "file" ? names(library.shown) == "C" && (try! Data(contentsOf: copy)) == list("C")
                         : !library.ownList && library.shown.isEmpty)
            try! FileManager.default.removeItem(at: slow)
        }
        await library.load()
        precondition(!FileManager.default.fileExists(atPath: copy.path) && !library.notice.isEmpty)
        library = relaunch()
        precondition(!library.ownList && library.country.id == "JP")

        // 복사본을 못 지웠어도 고른 국가로 열고 다시 지운다 (PAR-S2-R7)
        _ = save("own.m3u", list("A"))
        await library.load()
        precondition(library.shown.isEmpty && !FileManager.default.fileExists(atPath: copy.path))
        print("library test: OK")
    }
}
