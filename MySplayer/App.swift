// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// 화면 (PAR). 시험용 앱 인수는 run_device.sh에 있다.
import SwiftUI
import UniformTypeIdentifiers
import Translation

@main
struct MySplayerApp: App {
    init() {
        setvbuf(stdout, nil, _IOLBF, 0)  // 기록이 Mac에 바로 보이게
        // 화면의 task에서 하면, 전체 화면으로 갈 때 취소되고 나올 때 다시 실행된다
        Task { await Library.shared.load() }
        Task { await Captioner.shared.loadLanguages() }
        Task { await runTest() }
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

/// 앱 인수 -url의 방송을 열고, -seconds만큼 재생하면 끝낸다 (run_device.sh)
@MainActor
private func runTest() async {
    let captioner = Captioner.shared
    let arguments = UserDefaults.standard
    guard let url = arguments.string(forKey: "url") else { return }
    captioner.open(Channel(id: 0, name: "시험", url: url, referrer: arguments.string(forKey: "referrer") ?? "",
                           agent: arguments.string(forKey: "agent") ?? ""))
    let limit = arguments.double(forKey: "seconds")
    guard limit > 0 else { return }
    for _ in 0..<1200 where captioner.playedAt == nil && !captioner.failed { try? await Task.sleep(for: .milliseconds(100)) }
    if captioner.playedAt == nil {
        print("실패: 재생을 시작하지 못함")
        exit(1)
    }
    while captioner.playedFor < limit, !captioner.failed { try? await Task.sleep(for: .milliseconds(100)) }
    print("끝. \(captioner.summary)")
    exit(captioner.failed ? 1 : 0)  // devicectl --console이 끝나게
}

// MARK: - 화면

/// 1만 개가 넘을 수 있어, 자막처럼 상관없는 것이 바뀔 때는 다시 계산하지 않게 값만 받는다
struct ChannelList: View, Equatable {
    let channels: [Channel]
    let search: String
    let current: Channel?
    let favorites: [Channel]
    let showingFavorites: Bool

    var body: some View {
        let shown = search.isEmpty ? channels : channels.filter { $0.name.localizedStandardContains(search) }
        let keys = Set(favorites.map(\.key))
        List(shown) { channel in
            let playing = channel.key == current?.key, favorite = keys.contains(channel.key)
            let toggle = Button(favorite ? "즐겨찾기에서 빼기" : "즐겨찾기에 추가", systemImage: favorite ? "star.slash" : "star") {
                Library.shared.toggleFavorite(channel)
            }
            Button { if !playing || Captioner.shared.failed { Captioner.shared.open(channel) } } label: {
                HStack {
                    Text(channel.name).frame(maxWidth: .infinity, alignment: .leading)
                    if favorite, !showingFavorites {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("즐겨찾기")
                    }
                }.contentShape(Rectangle())
            }
            .foregroundStyle(playing ? Color.accentColor : .primary)
            .accessibilityAddTraits(playing ? .isSelected : [])
            .swipeActions { toggle.tint(.orange) }
            .contextMenu { toggle }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .overlay {
            if shown.isEmpty, !channels.isEmpty {
                Text("맞는 채널이 없습니다").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

let playlistTypes = ["m3u", "m3u8"].compactMap { UTType(filenameExtension: $0) }

struct BackupFile: FileDocument {
    static let readableContentTypes = playlistTypes
    let text: String

    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnknown) }  // 내보내기에만 쓴다

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// 즐겨찾기 관리 시트. 여기서 행을 눌러도 재생하지 않는다
struct FavoritesView: View {
    @ObservedObject private var library = Library.shared
    @State private var selected: Set<Int> = []
    @State private var ask: Ask?
    @State private var reading = false  // 복원할 파일을 읽는 중
    @State private var exporting = false
    @State private var backup: BackupFile?
    @State private var importing = false
    @Environment(\.dismiss) private var dismiss

    /// 시트 위에 띄우는 확인이나 알림
    private enum Ask {
        case remove(Set<Int>)
        case restore(list: [Channel], combined: [Channel])
        case failure(String, String)
    }

    var body: some View {
        let favorites = library.favorites
        NavigationStack {
            List(selection: $selected) {
                ForEach(favorites) { Text($0.name) }
                    .onMove { library.moveFavorites(from: $0, to: $1) }
            }
            .overlay { if favorites.isEmpty { Text("즐겨찾기가 없습니다").foregroundStyle(.secondary) } }
            .navigationTitle("즐겨찾기 관리").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { EditButton().disabled(favorites.isEmpty) }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("선택 삭제") { ask = .remove(selected) }.disabled(selected.isEmpty)
                    Button("모두 삭제") { ask = .remove(Set(favorites.map(\.id))) }.disabled(favorites.isEmpty)
                    Spacer()
                    Button("백업") {
                        backup = BackupFile(backupText(favorites))
                        exporting = true
                    }
                    .disabled(favorites.isEmpty)
                    .fileExporter(isPresented: $exporting, document: backup,
                                  contentType: playlistTypes[0], defaultFilename: backupName) { result in
                        if case .failure(let error) = result { ask = .failure("백업하지 못했습니다", error.localizedDescription) }
                    }
                    Button("복원") { importing = true }
                        .fileImporter(isPresented: $importing, allowedContentTypes: playlistTypes) { restore($0) }
                }
            }
            .disabled(reading)
        }
        .alert(title, isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }), presenting: ask) { ask in
            switch ask {
            case .remove(let ids):
                Button("삭제", role: .destructive) { change { $0.removeFavorites(ids) } }
                Button("취소", role: .cancel) {}
            case .restore(let list, let combined):
                if favorites.isEmpty {
                    Button("복원") { change { $0.restoreFavorites(list) } }
                } else {
                    Button("합치기") { change { $0.restoreFavorites(combined) } }
                    Button("바꾸기", role: .destructive) { change { $0.restoreFavorites(list) } }
                }
                Button("취소", role: .cancel) {}
            case .failure:
                Button("확인") {}
            }
        } message: { ask in
            switch ask {
            case .remove: Text("되돌릴 수 없습니다. 필요하면 먼저 백업하세요.")
            case .restore(let list, let combined):
                let counts = "파일에 채널 \(list.count)개가 있고, 그중 새 채널은 \(combined.count - favorites.count)개입니다."
                Text(favorites.isEmpty ? counts : counts + "\n합치기는 새 채널만 맨 뒤에 넣고, 바꾸기는 지금 즐겨찾기 \(favorites.count)개를 지우고 파일의 것을 넣습니다.")
            case .failure(_, let reason): Text(reason)
            }
        }
    }

    private var title: String {
        switch ask {
        case .remove(let ids): "채널 \(ids.count)개를 즐겨찾기에서 지울까요?"
        case .restore: "즐겨찾기를 복원할까요?"
        case .failure(let title, _): title
        case nil: ""
        }
    }

    private var backupName: String {
        "my_splayer-favorites-\(Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())).m3u"
    }

    /// 지운 id를 나중에 넣은 채널이 다시 쓸 수 있으므로 선택을 비운다
    private func change(_ action: (Library) -> Void) {
        action(library)
        selected = []
    }

    private func restore(_ picked: Result<URL, any Error>) {
        reading = true
        Task {
            do {
                let url = try picked.get(), favorites = library.favorites
                let (list, combined) = try await Task.detached { try readRestore(readPicked(url), into: favorites) }.value
                ask = .restore(list: list, combined: combined)
            } catch {
                ask = .failure("복원하지 못했습니다", error.localizedDescription)
            }
            reading = false
        }
    }
}

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("버전", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    LabeledContent("라이선스", value: "MIT")
                    Link("github.com/saibi/my_splayer_ios", destination: URL(string: "https://github.com/saibi/my_splayer_ios")!)
                } footer: {
                    Text("Copyright (c) 2026 Youngmin Kim")
                }
                Section {
                    Link("iptv-org/iptv", destination: URL(string: "https://github.com/iptv-org/iptv")!)
                } header: {
                    Text("채널 목록")
                } footer: {
                    Text("Unlicense (퍼블릭 도메인). 국가를 고를 때 받습니다.")
                }
                Section {
                    Link("KBS 온에어", destination: URL(string: "https://onair.kbs.co.kr")!)
                } footer: {
                    Text("공개 문서가 없는 KBS 서버의 기능을 씁니다. 방송의 권리는 KBS에 있습니다.")
                }
                Section {
                    Text("음성 인식과 번역은 기기 안에서 합니다. 영상과 음성을 밖으로 보내지 않습니다.")
                }
            }
            .navigationTitle("my_splayer").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
        }
    }
}

struct CountryPicker: View {
    @State private var text = ""
    @State private var importing = false
    @State private var reading = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if text.isEmpty {
                    Section {
                        Button { importing = true } label: { row("내 m3u 파일 열기...", chosen: Library.shared.ownList) }
                            .fileImporter(isPresented: $importing, allowedContentTypes: playlistTypes) { open($0) }
                    }
                }
                ForEach(findCountries(text)) { country in
                    Button {
                        Library.shared.choose(country)
                        dismiss()
                    } label: {
                        row(country.name, chosen: !Library.shared.ownList && country.id == Library.shared.country.id)
                    }
                }
            }
            .foregroundStyle(.primary)
            .disabled(reading)
            .alert("파일을 열지 못했습니다", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("확인") {}
            } message: { Text(failure ?? "") }
            .overlay { if findCountries(text).isEmpty { Text("맞는 국가가 없습니다").foregroundStyle(.secondary) } }
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "국가 검색")
            .navigationTitle("국가").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } } }
        }
    }
}

extension CountryPicker {
    private func row(_ name: String, chosen: Bool) -> some View {
        HStack {
            Text(name)
            Spacer()
            if chosen { Image(systemName: "checkmark") }
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func open(_ picked: Result<URL, any Error>) {
        reading = true
        Task {
            do {
                try await Library.shared.openFile(picked.get())
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
            reading = false
        }
    }
}

struct ContentView: View {
    @ObservedObject private var captioner = Captioner.shared
    @ObservedObject private var library = Library.shared
    @State private var size = CGSize(width: 1, height: 2)
    @State private var sheet: Sheet?
    @AppStorage("videoBelow") private var videoBelow = false  // 세로에서 영상을 목록 아래에
    @AppStorage("listHidden") private var listHidden = UIDevice.current.userInterfaceIdiom == .phone  // 가로에서 (LAP-Q2)
    @GestureState(resetTransaction: Transaction(animation: .default)) private var drag = 0.0

    private enum Sheet: String, Identifiable {
        case country, favorites, about
        var id: String { rawValue }
    }

    var body: some View {
        let wide = size.width > size.height
        let hidden = wide && listHidden
        let phone = wide && size.height < 500  // iPhone 가로
        let videoOnly = phone && hidden
        // 방향이나 자리가 바뀌어도 영상과 목록 뷰가 다시 만들어지지 않게 한 뷰 안에서 순서만 바꾼다
        let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            ForEach(wide || videoBelow ? [0, 1] : [1, 0], id: \.self) { part in
                if part == 0 {
                    let width: CGFloat? = wide ? (phone ? 280 : 320) : nil
                    // 없애면 스크롤 위치를 잃으므로 폭만 0으로 한다
                    list.frame(width: width).frame(width: hidden ? 0 : width, alignment: .trailing)
                        .clipped().disabled(hidden).accessibilityHidden(hidden)
                } else {
                    HStack(spacing: 0) {
                        if videoOnly { listButton.foregroundStyle(.white).frame(width: 44) }
                        VStack(spacing: 0) {
                            PlayerView()
                                .simultaneousGesture(swap(enabled: !wide))
                                .frame(height: wide ? nil : size.width * 9 / 16)
                                .overlay(alignment: .bottom) {
                                    if captioner.failed {
                                        Button("다시 연결") { captioner.reconnect() }.buttonStyle(.borderedProminent).padding(12)
                                    }
                                }
                            if !videoOnly { controls(wide: wide) }
                        }
                    }
                    .background { if !wide { Color(.systemBackground) } }  // 끄는 동안 목록이 비치지 않게
                    .offset(y: drag).zIndex(1)
                }
            }
        }
        .background { (videoOnly ? Color.black : Color(.systemBackground)).ignoresSafeArea() }
        .background {  // 자판이 올라와도 가로로 바뀐 것으로 보지 않게 자판을 뺀 크기를 잰다
            Color.clear.ignoresSafeArea(.keyboard).onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        }
        .translationTask(captioner.translation) { session in await captioner.installTranslation(with: session) }
        .alert("즐겨찾기가 꽉 찼습니다", isPresented: $library.full) { Button("확인") {} }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .country: CountryPicker()
            case .favorites: FavoritesView()
            case .about: AboutView()
            }
        }
    }

    /// 영상을 위나 아래로 끌어 목록과 자리를 바꾼다
    private func swap(enabled: Bool) -> some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .global)
            .updating($drag) { value, drag, _ in
                if enabled { drag = videoBelow ? min(0, value.translation.height) : max(0, value.translation.height) }
            }
            .onEnded { value in
                let move = value.translation
                if enabled, abs(move.height) > 80, abs(move.height) > abs(move.width) {
                    withAnimation { videoBelow = move.height > 0 }
                }
            }
    }

    private var listButton: some View {
        Button { withAnimation { listHidden.toggle() } } label: {
            Label("채널 목록", systemImage: "sidebar.left").labelStyle(.iconOnly).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityValue(listHidden ? "감춤" : "보임")
    }

    /// 영상 아래 줄
    private func controls(wide: Bool) -> some View {
        HStack(spacing: 16) {
            if wide { listButton.foregroundStyle(.primary) }
            Text(captioner.channel?.name ?? "채널을 고르세요").font(.headline).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let channel = captioner.channel {
                let favorite = library.favorites.contains { $0.key == channel.key }
                Button { library.toggleFavorite(channel) } label: {
                    Label("즐겨찾기", systemImage: favorite ? "star.fill" : "star").labelStyle(.iconOnly)
                }
                .foregroundStyle(favorite ? Color.accentColor : .primary)
                .accessibilityValue(favorite ? "켜짐" : "꺼짐")
            }
            Button { captioner.setCaptions(!captioner.captionsOn) } label: {
                Label("자막", systemImage: captioner.captionsOn ? "captions.bubble.fill" : "captions.bubble").labelStyle(.iconOnly)
            }
            .foregroundStyle(captioner.captionsOn ? Color.accentColor : .primary)
            .accessibilityValue(captioner.captionsOn ? "켜짐" : "꺼짐")
            if captioner.channel != nil {
                let code = Locale(identifier: captioner.language).language.languageCode?.identifier ?? ""
                Menu(languageName(captioner.language)) {
                    Picker("방송 언어", selection: Binding(get: { code }, set: { captioner.setLanguage($0) })) {
                        ForEach(captioner.languages, id: \.self) { Text(languageName($0)) }
                    }
                }
                .accessibilityLabel("방송 언어").accessibilityValue(languageName(captioner.language))
                if PiP.supported {
                    Button { PiP.current?.toggle() } label: {
                        Label(captioner.pip ? "PiP 닫기" : "PiP로 보기", systemImage: captioner.pip ? "pip.exit" : "pip.enter").labelStyle(.iconOnly)
                    }
                    .foregroundStyle(.primary)
                }
            }
            Menu {
                if captioner.channel != nil {
                    Button("다시 연결", systemImage: "arrow.clockwise") { captioner.reconnect() }
                    Button("재생 중단", systemImage: "stop") { captioner.stop() }
                }
                if !wide {  // 끌 수 없는 사용자를 위해
                    Button(videoBelow ? "영상을 위로" : "영상을 아래로", systemImage: videoBelow ? "arrow.up" : "arrow.down") {
                        withAnimation { videoBelow.toggle() }
                    }
                }
                Button("정보", systemImage: "info.circle") { sheet = .about }
            } label: {
                Label("더 보기", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
        }
        .padding(.horizontal, 16).frame(minHeight: 44)
    }

    private var listName: String { library.ownList ? "내 파일" : library.country.name }

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                Button { library.showFavorites(!library.showingFavorites) } label: {
                    Label("즐겨찾기만 보기", systemImage: library.showingFavorites ? "star.fill" : "star").labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                .accessibilityAddTraits(library.showingFavorites ? .isSelected : [])
                if library.showingFavorites {
                    Button("즐겨찾기 관리", systemImage: "list.bullet") { sheet = .favorites }
                        .labelStyle(.iconOnly).buttonStyle(.bordered)
                }
                Button { sheet = .country } label: {
                    HStack(spacing: 4) {
                        Text(listName).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("국가").accessibilityValue(listName)
                TextField("채널 검색", text: $library.search)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.done)
                if !library.search.isEmpty {
                    Button("지우기", systemImage: "xmark.circle.fill") { library.search = "" }
                        .labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            ChannelList(channels: library.shown, search: library.search, current: captioner.channel,
                        favorites: library.favorites, showingFavorites: library.showingFavorites)
                .equatable()
                .refreshable { await library.load() }
                .overlay {
                    if library.shown.isEmpty {
                        Text(library.shownNotice).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                    }
                }
        }
    }
}
