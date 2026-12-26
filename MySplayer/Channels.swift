// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// 채널 목록. my_splayer(macOS) app/main.swift의 채널 부분을 복사한 것이다. 그쪽이 바뀌면 직접 옮긴다.
// Foundation만 쓴다 (tests/test_channels.swift가 Mac에서 시험한다) (PAR).
import Foundation

struct Channel: Identifiable, Hashable {
    var id: Int
    let name: String
    let url: String
    var referrer = "", agent = ""  // 목록에 적힌 추가 헤더. 있어야만 열리는 채널이 있다
    var tvgID = ""                 // iptv-org의 채널 번호 ("CNNj.jp@SD"). 방송 언어를 짐작하는 데 쓴다

    /// 이것이 같으면 같은 채널이다. 이름과 id는 목록마다 다르다 (FAV)
    /// String끼리 비교하면 조합형과 완성형 한글처럼 서버에는 다른 주소가 같다고 나온다
    var key: [[UInt8]] { [url, referrer, agent].map { Array($0.utf8) } }

    /// 자동으로 만들어진 것은 조합형과 완성형 주소를 같다고 보아, 주소가 바뀌어도 화면이 옛 채널을 쥐고 있을 수 있다 (FMG)
    static func == (a: Channel, b: Channel) -> Bool { a.id == b.id && a.name == b.name && a.key == b.key && a.tvgID == b.tvgID }
}

/// 기본 목록(iptv-org)에 호출 부호로 적힌 지역 방송의 이름 (DCL-Q2)
let stationNames = [
    "HLAJ-DTV": "제주MBC", "HLAM-DTV": "목포MBC", "HLAN-DTV": "춘천MBC", "HLAO-DTV": "MBC충북",
    "HLAQ-DTV": "MBC강원영동", "HLAT-DTV": "여수MBC", "HLAW-DTV": "안동MBC", "HLCG-DTV": "G1방송",
    "HLCN-DTV": "광주MBC", "HLCQ-DTV": "대전MBC", "HLCT-DTV": "대구MBC", "HLCX-DTV": "전주MBC",
    "HLDE-DTV": "TBC대구방송", "HLDG-DTV": "KNN부산경남방송", "HLDH-DTV": "KBC광주방송", "HLDP-DTV": "UBC울산방송",
    "HLDQ-DTV": "JTV전주방송", "HLDR-DTV": "CJB청주방송", "HLKJ-DTV": "JIBS제주방송", "HLKU-DTV": "부산MBC",
    "HLQS-DTV": "OBS경인TV",
]

/// m3u의 줄. 앞뒤의 공백과 BOM을 뺀다
func playlistLines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}"))) }
}

/// #EXTINF의 속성에서 tvg-id를 읽는다. 받은 값이므로 쓰는 글자만 있을 때만 받는다
func readID(_ attributes: Substring) -> String {
    guard let found = attributes.range(of: #"(?<=\stvg-id=")[A-Za-z0-9.@_+&-]*(?=")"#, options: .regularExpression) else { return "" }
    return String(attributes[found])
}

/// m3u에서 이름과 http(s) 주소를 읽는다. 받은 파일이므로 이름의 제어 문자는 없앤다
func parsePlaylist(_ text: String) -> [Channel] {
    var channels: [Channel] = []
    var name: String?
    var tvgID = ""
    var options: [String: String] = [:]
    for line in playlistLines(text) {
        if line.hasPrefix("#EXTINF") {
            var quoted = false  // 속성 값에도 쉼표가 있을 수 있다
            let comma = line.firstIndex { c in
                if c == "\"" { quoted.toggle() }
                return c == "," && !quoted
            }
            name = comma.map { String(line[line.index(after: $0)...]) }
            tvgID = readID(comma.map { line[..<$0] } ?? line[...])
            options = [:]  // 앞 항목에 주소가 없었으면 그 헤더가 남아 있다
        } else if line.hasPrefix("#EXTVLCOPT:"), let equal = line.firstIndex(of: "=") {
            let value = String(line[line.index(after: equal)...])
            if value.count <= 1000, value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                options[String(line[..<equal].dropFirst("#EXTVLCOPT:".count))] = value
            }
        } else if !line.isEmpty, !line.hasPrefix("#") {
            // 제어 문자가 든 주소는 URL이 고쳐 읽어 통과시키지만 엔진에는 원문이 간다
            func clean(_ text: String) -> Bool {
                !text.contains(where: \.isNewline) && text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
            }
            // host는 %0A를 줄바꿈으로 바꿔 준다. 이름으로 쓰므로 함께 검사한다
            if clean(line), let url = URL(string: line), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
               let host = url.host, !host.isEmpty, clean(host) {
                var title = String(String.UnicodeScalarView((name ?? "").unicodeScalars.filter {
                    !CharacterSet.controlCharacters.contains($0)
                })).trimmingCharacters(in: .whitespaces)
                let first = title.prefix { $0 != " " }
                if let station = stationNames[String(first)] { title = station + title.dropFirst(first.count) }
                // ffmpeg는 소문자 스킴만 안다
                channels.append(Channel(id: channels.count, name: title.isEmpty ? host : title, url: scheme + line.dropFirst(scheme.count),
                                        referrer: options["http-referrer"] ?? "", agent: options["http-user-agent"] ?? "", tvgID: tvgID))
            }
            name = nil
            tvgID = ""
            options = [:]
        }
    }
    return channels
}

/// parsePlaylist로 다시 읽을 수 있는 m3u
func playlistText(_ channels: [Channel]) -> String {
    channels.map { channel in
        "#EXTINF:-1\(channel.tvgID.isEmpty ? "" : " tvg-id=\"\(channel.tvgID)\""),\(channel.name)\n"
            + (channel.referrer.isEmpty ? "" : "#EXTVLCOPT:http-referrer=\(channel.referrer)\n")
            + (channel.agent.isEmpty ? "" : "#EXTVLCOPT:http-user-agent=\(channel.agent)\n")
            + channel.url + "\n"
    }.joined()
}

/// KBS 온에어의 채널 목록. 뒤에 "/channel_code/<코드>"를 붙이면 채널 하나의 방송 주소를 준다 (KBS)
let kbsAPI = "https://cfpwwwapi.kbs.co.kr/api/v1/landing/live"

/// kbsAPI의 응답에서 TV와 지역국 1TV를 읽는다. 방송 주소는 곧 만료되므로 채널의 주소는 API 주소다.
/// 엔진(kbs.py)이 연결할 때마다 방송 주소로 바꾼다
func parseKBS(_ text: String) -> [Channel] {
    let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    let groups = (root?["channel"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    let items = groups.flatMap { $0["channel_master"] as? [Any] ?? [] }.compactMap { $0 as? [String: Any] }
    return numbered(items.compactMap { item in
        guard let type = item["channel_type"] as? String, let code = item["channel_code"] as? String,
              let title = item["title"] as? String, type == "TV" || type == "COUNTRY" && code.hasSuffix("_11"),
              code.range(of: #"\A[A-Za-z0-9_]+\z"#, options: .regularExpression) != nil else { return nil }
        // U+2028처럼 제어 문자가 아닌 줄바꿈도 없애야 즐겨찾기를 저장할 때 이름이 새 줄을 만들지 않는다
        let unsafe = CharacterSet.controlCharacters.union(.newlines)
        let name = String(String.UnicodeScalarView(title.unicodeScalars.filter { !unsafe.contains($0) }))
            .trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return nil }
        return Channel(id: 0, name: name.hasPrefix("KBS") ? name : "KBS " + name, url: "\(kbsAPI)/channel_code/\(code)", tvgID: "KBS.kr")
    })
}

/// 채널 하나의 API 응답에서 방송 주소를 고른다. 응답은 믿지 않는다 (my_splayer engine/kbs.py의 resolve)
func kbsStream(_ data: Data) -> URL? {
    let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    let items = (root?["channel_item"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    // cc는 자막 방송, preview는 미리 보기다. 정주행 채널은 대문자 TV로 온다
    guard let item = items.first(where: { ["tv", "local"].contains(($0["media_type"] as? String)?.lowercased()) }),
          let address = item["service_url"] as? String,
          address.range(of: #"\Ahttps://[A-Za-z0-9.-]+\.kbs\.co\.kr/[!-~]*\z"#, options: .regularExpression) != nil else { return nil }
    return URL(string: address)
}

/// 방송 언어를 채널의 국가로 짐작한다. 지역이 든 식별자("es-MX")이고, 국가를 모르면 한국어다 (PAR-Q3)
func language(of channel: Channel) -> String {
    guard let found = channel.tvgID.range(of: #"(?<=\.)[a-z]{2}(?=@|$)"#, options: .regularExpression) else { return "ko-KR" }
    let region = channel.tvgID[found] == "uk" ? "GB" : channel.tvgID[found].uppercased()
    let likely = Locale.Language(identifier: Locale.Language(identifier: "und-" + region).maximalIdentifier)
    guard let code = likely.languageCode?.identifier, code != "und" else { return "ko-KR" }
    return "\(code)-\(region)"
}

/// 순서대로 id를 다시 매긴다. 한 목록에서 id가 겹치면 다른 채널이 선택된다
func numbered(_ channels: [Channel]) -> [Channel] {
    channels.enumerated().map { index, channel in
        var channel = channel
        channel.id = index
        return channel
    }
}

/// 없는 채널만 list의 순서대로 맨 뒤에 넣는다. 화면의 목록이 가리키고 있으므로 있던 것의 id는 바꾸지 않는다
func merged(_ favorites: [Channel], _ list: [Channel]) -> [Channel] {
    var result = favorites, known = Set(favorites.map(\.key))
    var id = (favorites.map(\.id).max() ?? -1) + 1
    for channel in list where known.insert(channel.key).inserted {
        result.append(Channel(id: id, name: channel.name, url: channel.url, referrer: channel.referrer, agent: channel.agent,
                              tvgID: channel.tvgID))
        id += 1
    }
    return result
}

/// 없으면 맨 뒤에 넣고 있으면 뺀다
func toggled(_ favorites: [Channel], _ channel: Channel) -> [Channel] {
    let rest = favorites.filter { $0.key != channel.key }
    return rest.count < favorites.count ? rest : merged(rest, [channel])
}

/// 즐겨찾기 백업 파일. 다른 플레이어에서도 열린다 (FMG)
func backupText(_ favorites: [Channel]) -> String { "#EXTM3U\n" + playlistText(favorites) }

/// 채널 목록이 아니라 HLS 방송 하나의 재생목록인지. parsePlaylist는 그 안의 영상 조각을 채널로 읽는다
func isStream(_ text: String) -> Bool {
    playlistLines(text).contains { $0.hasPrefix("#EXT-X-TARGETDURATION") || $0.hasPrefix("#EXT-X-STREAM-INF") }
}

struct Refused: LocalizedError { let errorDescription: String? }

/// 받거나 여는 목록의 크기. iptv-org의 모든 채널이 2.6MB다 (2026-12-26)
let playlistLimit = 10_000_000

/// 앱 설정에 저장할 즐겨찾기의 크기. iOS는 너무 큰 설정을 받은 척하고 저장하지 않는다 (잰 값: 220만 자는 남고 430만 자는 없어짐).
/// playlistLimit보다 작아서 백업한 파일은 언제나 다시 열 수 있다
let favoritesLimit = 2_000_000

/// 즐겨찾기로 복원할 파일의 채널 (중복 제외). 바꾸면 지금 목록이 없어지므로 미심쩍은 파일은 받지 않는다 (FMG)
func readBackup(_ data: Data) throws -> [Channel] {
    // String(decoding:as:)은 다른 인코딩의 이름과 주소를 깨진 채로 읽는다
    guard let text = String(data: data, encoding: .utf8) else { throw Refused(errorDescription: "UTF-8로 저장된 파일이 아닙니다.") }
    if isStream(text) { throw Refused(errorDescription: "채널 목록이 아닙니다. 방송 하나의 재생목록입니다.") }
    let list = merged([], parsePlaylist(text))
    if list.isEmpty { throw Refused(errorDescription: "채널이 없는 파일입니다.") }
    return list
}

/// 복원할 파일의 채널과, 그것을 지금 즐겨찾기에 합친 것. 합친 것이 너무 크면 복원하지 않는다
func readRestore(_ data: Data, into favorites: [Channel]) throws -> (list: [Channel], combined: [Channel]) {
    let list = try readBackup(data), combined = merged(favorites, list)
    if playlistText(combined).utf8.count > favoritesLimit { throw Refused(errorDescription: "즐겨찾기로 쓰기에는 채널이 너무 많습니다.") }
    return (list, combined)
}

struct Country: Identifiable {
    let id: String  // iptv-org의 코드. 영국만 표준(GB)과 달리 UK다
    let name, english: String
}

/// iptv-org에 채널 목록이 있는 곳 (2026-12-25). 한국어 이름순이고 전체와 국제가 맨 앞이다
let countries: [Country] = {
    let codes = """
    AD AE AF AG AL AM AO AR AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BN BO BQ BR BS BY BZ CA CD CG CH CI CL
    CM CN CO CR CU CV CW CY CZ DE DK DO DZ EC EE EG EH ER ES ET FI FJ FO FR GE GF GG GH GL GM GN GP GQ GR GT
    GU GY HK HN HR HT HU ID IE IL IN IQ IR IS IT JM JO JP KE KG KH KM KN KP KR KW KZ LA LB LC LI LK LT LU LV
    LY MA MC MD ME MG MK ML MM MN MO MQ MR MT MU MV MW MX MY MZ NA NC NE NG NI NL NO NP NZ OM PA PE PF PG PH
    PK PL PR PS PT PY QA RE RO RS RU RW SA SD SE SG SI SK SL SM SN SO SR SS SV SX SY TD TG TH TJ TM TN TR TT
    TW TZ UA UG UK US UY UZ VA VC VE VG VN WS XK YE ZA ZW
    """
    let korean = Locale(identifier: "ko"), english = Locale(identifier: "en")
    let list = codes.split(whereSeparator: \.isWhitespace).map { code in
        let region = code == "UK" ? "GB" : String(code)
        return Country(id: String(code), name: korean.localizedString(forRegionCode: region) ?? region,
                       english: english.localizedString(forRegionCode: region) ?? region)
    }
    return [Country(id: "ALL", name: "전체", english: "All"), Country(id: "INT", name: "국제", english: "International")]
        + list.sorted { $0.name.compare($1.name, locale: korean) == .orderedAscending }
}()

/// 전체는 국가별 목록과 다른 곳에 있다 (FMG)
func listAddress(_ country: String) -> String {
    "https://iptv-org.github.io/iptv/" + (country == "ALL" ? "index.m3u" : "countries/\(country.lowercased()).m3u")
}

/// iptv-org 목록 앞에 KBS를 붙이는 곳 (AKS)
func hasKBS(_ country: String) -> Bool { ["ALL", "KR"].contains(country) }

/// 한국어나 영어 이름의 일부, 또는 코드로 찾는다. 코드가 맞는 것, 이름의 앞부분이 맞는 것이 먼저다
func findCountries(_ text: String) -> [Country] {
    let text = text.trimmingCharacters(in: .whitespaces)
    if text.isEmpty { return countries }
    func rank(_ country: Country) -> Int? {
        if country.id.caseInsensitiveCompare(text) == .orderedSame { return 0 }
        let at = [country.name, country.english].compactMap { name in
            name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]).map { $0.lowerBound == name.startIndex }
        }
        return at.isEmpty ? nil : at.contains(true) ? 1 : 2
    }
    return (0...2).flatMap { wanted in countries.filter { rank($0) == wanted } }
}

/// 다 받기 전에 크기를 센다. limit을 넘으면 nil
func collect<Bytes: AsyncSequence>(_ bytes: Bytes, limit: Int) async throws -> Data? where Bytes.Element == UInt8 {
    var data = Data()
    for try await byte in bytes {
        guard data.count < limit else { return nil }
        data.append(byte)
    }
    return data
}

/// 실패하면 nil. 전체를 10초와 playlistLimit으로 제한한다
func download(_ url: URL) async -> Data? {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForResource = 10
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    guard let (bytes, response) = try? await session.bytes(from: url),
          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return try? await collect(bytes, limit: playlistLimit)
}

/// 받은 목록의 채널. 잘못된 응답이 저장해 둔 목록을 덮어쓰지 않게, 글자가 깨졌거나 방송 하나의 재생목록이면 비운다
func readList(_ data: Data, parse: (String) -> [Channel] = parsePlaylist) -> [Channel] {
    guard let text = String(data: data, encoding: .utf8), !isStream(text) else { return [] }
    return parse(text)
}

/// 목록을 받아 saved에 저장한다. 받지 못했거나 채널이 없으면 저장해 둔 마지막 목록을 준다
func fetchList(_ address: String, saved: URL, parse: (String) -> [Channel] = parsePlaylist) async -> [Channel] {
    if let url = URL(string: address), let data = await download(url) {
        let channels = readList(data, parse: parse)
        if !channels.isEmpty {
            try? FileManager.default.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: saved, options: .atomic)
            return channels
        }
    }
    guard let data = try? Data(contentsOf: saved) else { return [] }
    return readList(data, parse: parse)
}
