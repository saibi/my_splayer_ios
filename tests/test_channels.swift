// AGENTS.md의 "로직 시험" 명령으로 실행한다. 앞부분은 my_splayer(macOS) selfCheck의 채널 검증을 옮긴 것이다.
import Foundation

@main struct Test {
    static func main() async {
        let list = parsePlaylist("""
        \u{FEFF}#EXTM3U\r
        # 설명\r
        #EXTINF:-1 tvg-name="a, b" group-title="G",채널\u{0007} 1 (1080p)\r
        https://example.com/1.m3u8\r
        #EXTINF:-1,나쁜 주소
        file:///etc/passwd
        http://example.com/2.m3u8
        #EXTINF:-1,마지막
        #EXTVLCOPT:x=1
        HTTPS://example.com/3.m3u8
        """)
        precondition(list.map(\.name) == ["채널 1 (1080p)", "example.com", "마지막"], "\(list)")
        precondition(list.map(\.id) == [0, 1, 2])
        precondition(parsePlaylist("").isEmpty)

        let stations = """
        #EXTINF:-1 tvg-id="HLANDTV.kr@SD",HLAN-DTV (480p) [Not 24/7]
        https://example.com/1.m3u8
        #EXTINF:-1,HLAO-DTV
        https://example.com/2.m3u8
        #EXTINF:-1 http-referrer="http://example.com/",TV HLAN-DTV
        #EXTVLCOPT:http-referrer=http://example.com/?a=b
        #EXTVLCOPT:http-user-agent=A\u{1}B
        https://example.com/3.m3u8
        https://example.com/4.m3u8
        """
        precondition(parsePlaylist(stations).map(\.referrer) == ["", "", "http://example.com/?a=b", ""])
        precondition(parsePlaylist(stations).allSatisfy { $0.agent.isEmpty })  // 제어 문자가 있으면 버린다
        let missing = "#EXTINF:-1,A\n#EXTVLCOPT:http-referrer=https://example.com/\n#EXTVLCOPT:http-user-agent=X\n"
            + "#EXTINF:-1,B\nhttps://example.com/b.m3u8"  // A에 주소가 없다
        precondition(parsePlaylist(missing).map { [$0.name, $0.referrer, $0.agent] } == [["B", "", ""]])
        precondition(parsePlaylist(stations).map(\.name) == ["춘천MBC (480p) [Not 24/7]", "MBC충북", "TV HLAN-DTV", "example.com"])
        precondition(parsePlaylist("https://example.com/a\u{0}b\nhttps://example.com/ok").map(\.url) == ["https://example.com/ok"])

        // 즐겨찾기 (FAV): 쓰고 읽어도 같고, 잘못된 항목만 빠진다
        let channels = parsePlaylist(stations + "\n#EXTINF:-1 a=\"1,2\",쉼표, \"따옴표\"\n#EXTVLCOPT:http-user-agent=A/1 (x=y)\nhttps://example.com/5")
        precondition(channels.count == 5 && channels[4].agent == "A/1 (x=y)" && channels[4].name == "쉼표, \"따옴표\"")
        precondition(parsePlaylist(playlistText(channels)) == channels)
        let broken = [channels[0], Channel(id: 9, name: "나쁜 주소", url: "file:///etc/passwd", referrer: "x"), channels[2], channels[3]]
        precondition(parsePlaylist(playlistText(broken)).map(\.key) == [0, 2, 3].map { channels[$0].key })
        // 이름이 없으면 호스트가 이름이 되는데, 디코딩된 줄바꿈이 저장할 때 새 항목을 만들면 안 된다
        precondition(parsePlaylist("https://a%0Ahttps%3A%2F%2Fb.example.com/x\nhttps://a%E2%80%A8b/x\nhttps://example.com/ok").map(\.name) == ["example.com"])
        precondition(parsePlaylist("HTTPS://Example.com/A?b=C").map(\.url) == ["https://Example.com/A?b=C"])  // ffmpeg는 대문자 스킴을 모른다
        // KBS: TV와 지역 1TV만, 잘못된 항목만 빼고 읽는다
        let kbs = parseKBS(#"""
        {"channel": [
          {"channel_master": [
            {"channel_type": "TV", "channel_code": "11", "title": "1TV", "item": []},
            {"channel_type": "TV", "channel_code": "81", "title": "KBS NEWS 24"},
            {"channel_type": "TV", "channel_code": "12"},
            {"channel_type": "TV", "channel_code": 13, "title": "숫자 코드"},
            {"channel_type": "TV", "channel_code": "../x", "title": "나쁜 코드"},
            {"channel_type": "TV", "channel_code": "14\n", "title": "나쁜 코드"},
            {"channel_type": "TV", "channel_code": "", "title": "빈 코드"},
            {"channel_type": "TV", "channel_code": "15", "title": " \u2028 "},
            "글자", null
          ]},
          {"channel_master": [{"channel_type": "TV", "channel_code": "nvod1", "title": "쌈\n\u2028https://example.com/x\u2029\u0085, 마이웨이"}]},
          {"channel_master": [{"channel_type": "RADIO", "channel_code": "21", "title": "1라디오"}]},
          {"channel_master": [
            {"channel_type": "COUNTRY", "channel_code": "10_11", "title": "부산1TV"},
            {"channel_type": "COUNTRY", "channel_code": "10_21", "title": "부산1라디오"}
          ]},
          {"channel_master": [{"channel_type": "DMB", "channel_code": "51", "title": "DMB STAR"}]},
          {"channel_master": "글자"}, 1
        ]}
        """#)
        precondition(kbs.map(\.name) == ["KBS 1TV", "KBS NEWS 24", "KBS 쌈https://example.com/x, 마이웨이", "KBS 부산1TV"], "\(kbs)")
        precondition(kbs[3].url == "https://cfpwwwapi.kbs.co.kr/api/v1/landing/live/channel_code/10_11")
        precondition(["", "<html>", "[]", "{}", #"{"channel": {}}"#].allSatisfy { parseKBS($0).isEmpty })
        let joined = numbered(kbs + channels)
        precondition(joined.map(\.id) == Array(0..<9) && joined.map(\.key) == (kbs + channels).map(\.key))
        precondition(parsePlaylist(playlistText(joined)) == joined)

        let composed = Channel(id: 0, name: "가", url: "https://example.com/\u{AC00}")
        let decomposed = Channel(id: 0, name: "가", url: "https://example.com/\u{1100}\u{1161}")  // 화면에는 같아도 다른 주소다
        precondition(toggled(toggled([], composed), decomposed).count == 2)
        precondition(composed != decomposed)  // 같다고 하면 채널 목록이 갱신되지 않는다
        let a = Channel(id: 7, name: "가", url: "https://example.com/a"), renamed = Channel(id: 8, name: "나", url: a.url)
        let withReferrer = Channel(id: 7, name: "가", url: a.url, referrer: "r"), withAgent = Channel(id: 7, name: "가", url: a.url, agent: "r")
        let three = [a, withReferrer, withAgent].reduce([]) { toggled($0, $1) }
        precondition(three.map(\.id) == [0, 1, 2] && three.map(\.key) == [a, withReferrer, withAgent].map(\.key))  // 헤더가 다르면 따로
        precondition(toggled(three, renamed) == [three[1], three[2]])  // 이름만 다르면 같은 채널이다. 남은 것의 id는 그대로
        precondition(toggled(toggled(three, withReferrer), withReferrer).map(\.id) == [0, 2, 3])

        // 백업과 복원 (FMG)
        let moved = [channels[3], channels[0], channels[4], channels[2], channels[1]]
        let backup = parsePlaylist(backupText(moved))
        precondition(backupText(moved).hasPrefix("#EXTM3U\n") && backup.map(\.name) == moved.map(\.name) && backup.map(\.key) == moved.map(\.key))
        let b = Channel(id: 0, name: "b", url: "https://example.com/b"), c = Channel(id: 7, name: "c", url: "https://example.com/c")
        let both = [three[2], three[0]]  // id가 2, 0인 채널
        let combined = merged(both, [b, renamed, c, b])  // 새 것, 이름만 다른 것, 새 것, 파일 안의 중복
        precondition(Array(combined.prefix(2)) == both && combined.map(\.id) == [2, 0, 3, 4] && combined.map(\.name) == ["가", "가", "b", "c"])
        precondition(merged([], [renamed, c, c, b]).map(\.name) == ["나", "c", "b"])
        precondition(isStream("#EXTM3U\r\n#EXT-X-VERSION:3\r\n#EXT-X-TARGETDURATION:6\r\n#EXTINF:6,\r\nhttps://example.com/1.ts"))
        precondition(isStream("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhttps://example.com/1.m3u8"))
        precondition(["TARGETDURATION:6", "STREAM-INF:BANDWIDTH=1"].allSatisfy { isStream("\u{FEFF}#EXT-X-\($0)\nhttps://example.com/1") })
        precondition(!isStream(backupText(moved)) && !isStream("#EXTM3U\n#EXTINF:-1,#EXT-X-STREAM-INF\nhttps://example.com/1"))
        let korean = Data("#EXTINF:-1,".utf8) + Data([0xBC, 0xAD, 0xBF, 0xEF]) + Data("\nhttps://example.com/1".utf8)  // CP949로 쓴 "서울"
        for data in [korean, Data("#EXTM3U\n".utf8), Data("#EXTM3U\n#EXT-X-TARGETDURATION:6\nhttps://example.com/1.ts".utf8), Data("http://:80/a".utf8)] {
            precondition((try? readBackup(data)) == nil)
        }
        // 받은 목록도 깨졌거나 방송 하나의 재생목록이면 저장해 둔 것을 덮어쓰지 않는다 (PAR-S1-R6)
        for data in [korean, Data("#EXTM3U\n#EXT-X-TARGETDURATION:6\nhttps://example.com/1.ts".utf8)] { precondition(readList(data).isEmpty) }
        precondition(readList(Data(stations.utf8)).count == 4)
        precondition((try! readBackup(Data((backupText(moved) + backupText([moved[0]])).utf8))).map(\.key) == moved.map(\.key))

        let saved = FileManager.default.temporaryDirectory.appendingPathComponent("my_splayer-check-\(getpid()).m3u")
        let refused = "https://127.0.0.1:1/"  // 바로 거절되는 주소
        let bytes = AsyncStream<UInt8> { stream in
            for _ in 0..<5 { stream.yield(65) }
            stream.finish()
        }
        let fits = try! await collect(bytes, limit: 5)
        precondition(fits?.count == 5)
        let endless = AsyncStream<UInt8> { 65 }  // 끝까지 받으려 하면 여기서 멈춘다
        let tooBig = try! await collect(endless, limit: 5)
        precondition(tooBig == nil)

        let none = await fetchList(refused, saved: saved)
        precondition(none.isEmpty)
        try! Data(stations.utf8).write(to: saved)
        let last = await fetchList(refused, saved: saved)
        precondition(last.count == 4)
        try! Data(#"{"channel": [{"channel_master": [{"channel_type": "TV", "channel_code": "11", "title": "1TV"}]}]}"#.utf8).write(to: saved)
        let lastKBS = await fetchList(refused, saved: saved, parse: parseKBS)
        precondition(lastKBS.map(\.name) == ["KBS 1TV"])
        try? FileManager.default.removeItem(at: saved)

        precondition(countries.count == 195 && countries.prefix(2).map(\.id) == ["ALL", "INT"] && Set(countries.map(\.id)).count == 195)
        precondition(["all", "전체"].allSatisfy { findCountries($0).first?.id == "ALL" })
        precondition(listAddress("ALL") == "https://iptv-org.github.io/iptv/index.m3u" && listAddress("KR").hasSuffix("/countries/kr.m3u"))
        precondition(Set(countries.map(\.id).filter(hasKBS)) == ["ALL", "KR"])
        precondition(["일본", " japan ", "jp"].allSatisfy { findCountries($0).map(\.id) == ["JP"] })
        precondition(findCountries("일").first?.id == "JP" && findCountries("일").contains { $0.id == "DE" })
        precondition(["us", "de"].allSatisfy { findCountries($0).first?.id == $0.uppercased() })
        precondition(findCountries("uk").first?.name == "영국" && findCountries("Cote").first?.id == "CI")
        precondition(findCountries("없는 나라").isEmpty)
        precondition(findCountries("").count == 195)

        // tvg-id: 쓰고 읽어도 같고, 이상한 값은 버리고, 같은 채널인지 비교할 때는 보지 않는다 (PAR)
        let ids = parsePlaylist("""
        #EXTINF:-1 tvg-id="CNNj.jp@SD" tvg-name="x",A
        https://example.com/1
        #EXTINF:-1 tvg-id="a b.jp",B
        https://example.com/2
        #EXTINF:-1,tvg-id="c.jp",C
        https://example.com/3
        #EXTINF:-1 tvg-id="d.jp",D
        #EXTINF:-1,E
        https://example.com/5
        https://example.com/6
        """)
        precondition(ids.map(\.tvgID) == ["CNNj.jp@SD", "", "", "", ""], "\(ids)")
        precondition(parsePlaylist(playlistText(ids)) == ids && merged([], ids).map(\.tvgID) == ids.map(\.tvgID))
        precondition(kbs.allSatisfy { $0.tvgID == "KBS.kr" } && merged([ids[0]], [Channel(id: 0, name: "", url: ids[0].url)]).count == 1)

        func spoken(_ id: String) -> String { language(of: Channel(id: 0, name: "", url: "", tvgID: id)) }
        precondition(["CNNj.jp@SD", "BBC.uk", "Azteca.mx@HD", "KBS.kr", "a.b.us"].map(spoken) == ["ja-JP", "en-GB", "es-MX", "ko-KR", "en-US"])
        precondition(["", "x", "x.jpn", "x.int@SD", "jp"].allSatisfy { spoken($0) == "ko-KR" })

        // KBS의 방송 주소
        func stream(_ items: String) -> String? { kbsStream(Data("{\"channel_item\": \(items)}".utf8))?.absoluteString }
        func one(_ url: String, _ type: String = "tv") -> String { "[{\"media_type\": \"\(type)\", \"service_url\": \"\(url)\"}]" }
        let good = "https://a-1.gscdn.kbs.co.kr/x/playlist.m3u8?Policy=a_b~&Key=1"
        precondition(stream("""
        [1, {"media_type": "cc", "service_url": "https://cc.kbs.co.kr/"}, {"media_type": null},
         {"media_type": "preview", "service_url": "https://p.kbs.co.kr/"}, {"media_type": "TV", "service_url": "\(good)"},
         {"media_type": "tv", "service_url": "https://second.kbs.co.kr/"}]
        """) == good)
        precondition(stream(one(good, "local")) == good)
        precondition(["https://example.com/a.kbs.co.kr/", "http://a.kbs.co.kr/x", "https://kbs.co.kr.example.com/", "https://a.kbs.co.kr/a b",
                      "https://a.kbs.co.kr/a\\n", "https://a.kbs.co.kr/a\\t", "https://x@a.kbs.co.kr/", "https://a.kbs.co.kr"]
            .allSatisfy { stream(one($0)) == nil })
        precondition(stream("[]") == nil && stream(one(good, "radio")) == nil && stream("{}") == nil && stream("[{\"media_type\": \"tv\"}]") == nil)
        precondition(["", "<html>", "[]", "{}"].allSatisfy { kbsStream(Data($0.utf8)) == nil })
        print("channels test: OK")
    }
}
