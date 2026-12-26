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
            .listRowBackground(Color.clear)  // 가로에서는 영상 위에 겹친다
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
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
    @State private var size = CGSize(width: 1, height: 2)  // 안전 영역의 크기. 자판이 올라와도 그대로다
    @State private var free = CGRect.zero  // 자판까지 뺀 안전 영역
    @State private var sheet: Sheet?
    @State private var peek = false  // 가로에서 목록을 여는 버튼을 잠깐 보인다
    @State private var dragStart: DragStart?
    @AppStorage("videoBelow") private var videoBelow = false  // 세로에서 영상을 목록 아래에
    @AppStorage("listHidden") private var listHidden = UIDevice.current.userInterfaceIdiom == .phone  // 가로에서 (LAP-Q2)
    @AppStorage("listWidth") private var listWidth = UIDevice.current.userInterfaceIdiom == .phone ? 280.0 : 320.0  // 가로에서 (OVL-Q2)
    @GestureState private var widening = 0.0
    @GestureState private var pull: DragGesture.Value?  // 영상을 끄는 중
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private struct DragStart {
        let volume: Double
        let outputs: [String]
        let brightness: Double?
        let left: Bool
    }

    private enum Sheet: String, Identifiable {
        case country, favorites, about
        var id: String { rawValue }
    }

    var body: some View {
        let wide = size.width > size.height && size.width >= 480  // 더 작은 창에서는 목록이 영상을 거의 덮는다 (OVL-Q4)
        let hidden = wide && listHidden
        let width = panelWidth(widened(listWidth, by: widening, in: size.width), in: size.width)
        let covered = wide && !hidden ? width : 0
        let typing = free.height < size.height - 1  // 자판이 올라와 있다
        // 방향이나 자리가 바뀌어도 영상과 목록 뷰가 다시 만들어지지 않게 한 뷰 안에서 배치와 순서만 바꾼다
        let layout = wide ? AnyLayout(ZStackLayout(alignment: .leading)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            ForEach(!wide && videoBelow ? [0, 1] : [1, 0], id: \.self) { part in
                if part == 0 {
                    VStack(spacing: 0) {
                        list
                        if wide, !typing || free.height > 300 { controls(wide: true) }  // iPhone에서 자판과 함께 두면 채널이 안 보인다
                    }
                    .frame(width: wide ? width : nil)
                    .background {
                        if wide { Rectangle().fill(.regularMaterial).overlay(.black.opacity(0.55)).ignoresSafeArea() }
                    }
                    .environment(\.colorScheme, wide ? .dark : scheme)
                    .overlay(alignment: .topTrailing) { if wide { handle(width: width) } }
                    // 없애면 스크롤 위치를 잃으므로 화면 밖으로 옮긴다
                    .offset(x: hidden ? -(width + free.minX + 40) : 0)
                    .disabled(hidden).accessibilityHidden(hidden)
                } else {
                    VStack(spacing: 0) {
                        PlayerView(covered: covered > 0 ? free.minX + covered : 0, bottom: wide && typing ? free.maxY : .infinity) {
                            if !wide { return }
                            if listHidden { withAnimation { peek.toggle() } } else { showList(false) }
                        }
                        .simultaneousGesture(dragging(wide: wide, covered: covered))
                        .ignoresSafeArea(.all, edges: wide ? .all : [])
                        .frame(height: wide ? nil : size.width * 9 / 16)
                        .overlay(alignment: .bottom) {
                            if captioner.failed {
                                Button("다시 연결") { captioner.reconnect() }.buttonStyle(.borderedProminent).padding(12).padding(.leading, covered)
                            }
                        }
                        .overlay { volumeSign.padding(.leading, covered) }
                        .overlay(alignment: .leading) {
                            if hidden, peek || voiceOver || captioner.channel == nil {
                                listButton.foregroundStyle(.white).frame(width: 48, height: 48).glassEffect(.regular.interactive()).padding(.leading, 8)
                            }
                        }
                        if !wide { controls(wide: false) }
                    }
                }
            }
        }
        .background { (wide ? Color.black : Color(.systemBackground)).ignoresSafeArea() }
        .background { VolumeView().frame(width: 100, height: 40).opacity(0.011).allowsHitTesting(false).accessibilityHidden(true) }
        .background {  // 자판이 올라와도 가로로 바뀐 것으로 보지 않게 자판을 뺀 크기를 따로 잰다. 재는 것이 ignoresSafeArea보다 안쪽이어야 한다
            Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }.ignoresSafeArea(.keyboard)
        }
        .background { Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { free = $0 } }
        .statusBarHidden(hidden).persistentSystemOverlays(hidden ? .hidden : .automatic)
        .onChange(of: pull == nil) { _, ended in if ended { dragStart = nil } }
        .task(id: peek) {
            guard peek, (try? await Task.sleep(for: .seconds(4))) != nil else { return }
            withAnimation { peek = false }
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

    private func showList(_ on: Bool) {
        withAnimation { (listHidden, peek) = (!on, false) }
        if !on { searching = false }
    }

    private var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }?.screen ?? scenes.first?.screen
    }

    private func isLeft(_ value: DragGesture.Value, covered: Double) -> Bool {
        isLeftDrag(startX: value.startLocation.x, free: free, covered: covered)
    }

    /// 영상을 옆으로 밀어 목록을 열고 닫기(가로), 위아래로 끌어 밝기(왼쪽)/볼륨(오른쪽), 빠르게 쓸어 목록과 자리 바꾸기(세로)
    private func dragging(wide: Bool, covered: Double) -> some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .global)
            .updating($pull) { value, pull, _ in pull = value }
            .onChanged { value in
                if dragStart == nil {
                    let left = isLeft(value, covered: covered)
                    dragStart = DragStart(volume: VolumeView.now, outputs: VolumeView.outputs,
                                          brightness: left ? screen.map { Double($0.brightness) } : nil, left: left)
                }
                guard let start = dragStart, let base = start.brightness, let screen else { return }
                if case .brightness(let change) = dragAction(x: value.translation.width, y: value.translation.height, speed: 0, wide: wide, left: true) {
                    screen.brightness = CGFloat(min(max(base + change, 0), 1))
                } else {
                    screen.brightness = CGFloat(base)
                }
            }
            .onEnded { value in
                let start = dragStart
                dragStart = nil
                let left = start?.left ?? isLeft(value, covered: covered)
                switch dragAction(x: value.translation.width, y: value.translation.height, speed: value.velocity.height, wide: wide, left: left) {
                case .list(let show):
                    if let base = start?.brightness { screen?.brightness = CGFloat(base) }
                    showList(show)
                case .swap(let below):
                    if let base = start?.brightness { screen?.brightness = CGFloat(base) }
                    withAnimation { videoBelow = below }
                case .volume(let change):
                    // 끄는 동안 이어폰을 꽂았거나 옆면 버튼을 눌렀으면 그대로 둔다. 스피커에 맞춘 큰 값이 이어폰에 들어간다.
                    // 볼륨 값이 같아도 출력이 다르면 소리 크기가 다르다
                    guard let start, let slider = VolumeView.slider, VolumeView.now == start.volume, VolumeView.outputs == start.outputs else { return }
                    slider.value = Float(min(max(start.volume + change, 0), 1))
                    if change > 0 { captioner.player.isMuted = false }
                case .brightness(let change):
                    if let base = start?.brightness { screen?.brightness = CGFloat(min(max(base + change, 0), 1)) }
                case .none:
                    if let base = start?.brightness { screen?.brightness = CGFloat(base) }
                }
            }
    }

    /// 끄는 동안 바뀔 볼륨이나 밝기를 보여준다
    @ViewBuilder private var volumeSign: some View {
        if let pull, let start = dragStart {
            switch dragAction(x: pull.translation.width, y: pull.translation.height, speed: 0, wide: true, left: start.left) {
            case .volume(let change) where VolumeView.slider != nil:
                let value = min(max(start.volume + change, 0), 1)
                signView(icon: value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", value: value)
            case .brightness(let change) where start.brightness != nil:
                let value = min(max((start.brightness ?? 0) + change, 0), 1)
                signView(icon: "sun.max.fill", value: value)
            default: EmptyView()
            }
        }
    }

    private func signView(icon: String, value: Double) -> some View {
        HStack {
            Image(systemName: icon)
            ProgressView(value: value).frame(width: 120).tint(.white)
            Text("\(Int((value * 100).rounded()))").monospacedDigit()
        }
        .foregroundStyle(.white).padding(12).background(.black.opacity(0.6), in: Capsule()).allowsHitTesting(false)
    }

    /// 끌어서 목록 폭을 바꾸는 손잡이. 가운데에 두면 폭이 최대일 때 일시정지 버튼과 겹친다
    private func handle(width: Double) -> some View {
        Capsule().fill(.white).frame(width: 5, height: 48).padding(3).background(.black.opacity(0.5), in: Capsule())
            .frame(width: 28, height: 88).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .updating($widening) { value, widening, _ in widening = value.translation.width }
                .onEnded { widen($0.translation.width) })
            .accessibilityElement().accessibilityLabel("목록 폭").accessibilityValue("\(Int(width))")
            .accessibilityAdjustableAction { widen($0 == .increment ? 40 : -40) }
            .offset(x: 20, y: max(0, size.height / 4 - 44))
    }

    private func widen(_ change: Double) { listWidth = widened(listWidth, by: change, in: size.width) }

    private var listButton: some View {
        Button { showList(listHidden) } label: {
            Label("채널 목록", systemImage: "sidebar.left").labelStyle(.iconOnly).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityValue(listHidden ? "감춤" : "보임")
    }

    /// 채널 이름과 버튼들. 세로에서는 영상 아래에, 가로에서는 목록 아래에 두 줄로 둔다
    @ViewBuilder private func controls(wide: Bool) -> some View {
        let name = Text(captioner.channel?.name ?? "채널을 고르세요").font(.headline).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        if wide {
            VStack(spacing: 0) {
                HStack { name; listButton.foregroundStyle(.primary) }
                HStack(spacing: 12) { buttons(wide: true) }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .padding(.horizontal, 16)
        } else {
            HStack(spacing: 16) { name; buttons(wide: false) }.padding(.horizontal, 16).frame(minHeight: 44)
        }
    }

    @ViewBuilder private func buttons(wide: Bool) -> some View {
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
            Menu {
                // 국가로 짐작한 언어는 고를 수 있는 것이 아닐 수 있고, 좁으면 이름이 잘린다
                if !captioner.languages.contains(code) { Text(languageName(captioner.language)) }
                Picker("방송 언어", selection: Binding(get: { code }, set: { captioner.setLanguage($0) })) {
                    ForEach(captioner.languages, id: \.self) { Text(languageName($0)) }
                }
            } label: { Text(languageName(captioner.language)).lineLimit(1) }
            .layoutPriority(wide ? -1 : 0)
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
            if !wide {  // 쓸어 넘길 수 없는 사용자를 위해
                Button(videoBelow ? "영상을 위로" : "영상을 아래로", systemImage: videoBelow ? "arrow.up" : "arrow.down") {
                    withAnimation { videoBelow.toggle() }
                }
            }
            Button("정보", systemImage: "info.circle") { sheet = .about }
        } label: {
            Label("더 보기", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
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
                    .focused($searching)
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
