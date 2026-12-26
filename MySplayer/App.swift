// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// 화면. 앱 인수로 -url을 주면 바로 시작하고, -seconds가 지나면 끝낸다 (run_device.sh).
import AVKit
import SwiftUI
import Translation

@main
struct MySplayerApp: App {
    init() { setvbuf(stdout, nil, _IOLBF, 0) }  // 기록이 Mac에 바로 보이게

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @StateObject private var captioner = Captioner()
    @State private var address = ""
    @State private var language = "ja-JP"
    private let arguments = UserDefaults.standard

    var body: some View {
        VStack(spacing: 0) {
            VideoPlayer(player: captioner.player)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    if !captioner.caption.isEmpty {
                        Text(captioner.caption)
                            .font(.headline).foregroundStyle(.white).multilineTextAlignment(.center)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                            .padding(8).allowsHitTesting(false)
                    }
                }
            HStack {
                TextField("방송 주소 (.m3u8)", text: $address)
                    .textFieldStyle(.roundedBorder).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Picker("방송 언어", selection: $language) {
                    ForEach(["en-US", "ja-JP", "es-ES", "de-DE", "ko-KR"], id: \.self) { code in
                        Text(Locale(identifier: "ko").localizedString(forLanguageCode: String(code.prefix(2))) ?? code)
                    }
                }.labelsHidden()
                Button(captioner.running ? "중지" : "시작") {
                    captioner.running ? captioner.stop() : captioner.start(address, language: language, delay: 15, limit: nil)
                }.buttonStyle(.borderedProminent)
            }.padding(8)
            ScrollView {
                Text(captioner.lines.joined(separator: "\n"))
                    .font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }.defaultScrollAnchor(.bottom)
        }
        .translationTask(captioner.translation) { session in await captioner.translate(with: session) }
        .onAppear(perform: autostart)
    }

    private func autostart() {
        guard let url = arguments.string(forKey: "url") else { return }
        captioner.player.isMuted = arguments.bool(forKey: "muted")
        let limit = arguments.double(forKey: "seconds")
        captioner.start(url, language: arguments.string(forKey: "lang") ?? language,
                        delay: arguments.object(forKey: "delay") == nil ? 15 : arguments.double(forKey: "delay"),
                        limit: limit > 0 ? limit : nil) {
            if limit > 0 { exit(0) }  // devicectl --console이 끝나게
        }
    }
}
