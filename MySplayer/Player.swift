// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// 영상과 그 위의 글자. iOS 기본 재생 화면을 쓴다 (PAR).
import AVKit
import Combine
import MediaPlayer
import SwiftUI

/// 전체 화면에서는 SwiftUI가 화면을 갱신하지 않는다. 그래서 글자는 UIKit으로 그리고 값은 Captioner에서 직접 받는다
struct PlayerView: UIViewControllerRepresentable {
    var covered = 0.0  // 목록이 가린 왼쪽 폭
    var bottom = Double.infinity  // 자판의 위 끝
    let tapped: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = AVPlayerViewController()
        controller.allowsPictureInPicturePlayback = false  // 기본 PiP에는 우리 자막이 나오지 않는다. PiP.swift가 대신한다
        controller.requiresLinearPlayback = true           // 되감기를 막는다 (PAR-Q5)
        controller.delegate = context.coordinator
        if let area = controller.contentOverlayView {
            let overlay = Overlay()
            overlay.frame = area.bounds
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            area.addSubview(overlay)
            context.coordinator.pip = PiP(in: area)
            context.coordinator.overlay = overlay
        }
        // 기본 조작이 보이는지 알려 주는 API가 없어 탭을 함께 받는다
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        controller.view.addGestureRecognizer(tap)
        context.coordinator.playerWatch = Captioner.shared.$player.sink { [weak controller] in controller?.player = $0 }
        // 가로에서 기본 조작이 나오면 이 컨트롤러가 상태 막대의 글자를 희게 하고, 세로로 돌아와도 그대로 둔다. 한 겹 감싸면 iOS가 바탕에 맞춘다
        let host = UIViewController()
        host.addChild(controller)
        controller.view.frame = host.view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(controller.view)
        controller.didMove(toParent: host)
        return host
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        context.coordinator.tapped = tapped
        context.coordinator.overlay?.cover(left: covered, bottom: bottom, animated: context.transaction.animation != nil)
    }

    @MainActor
    final class Coordinator: NSObject, @MainActor AVPlayerViewControllerDelegate, @MainActor UIGestureRecognizerDelegate {
        var playerWatch: AnyCancellable?
        var pip: PiP?
        var tapped: () -> Void = {}
        fileprivate weak var overlay: Overlay?

        @objc func tap() { tapped() }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        /// 일시정지 같은 기본 조작의 버튼을 누른 것은 세지 않는다
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            !sequence(first: touch.view, next: { $0?.superview }).contains { $0 is UIControl }
        }

        private func setFullScreen(_ on: Bool) {
            Captioner.shared.fullScreen = on
            overlay?.setNeedsLayout()  // 가로에서는 크기가 그대로라 저절로 불리지 않는다
        }

        func playerViewController(_ controller: AVPlayerViewController,
                                  willBeginFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator) {
            coordinator.animate(alongsideTransition: nil) { if !$0.isCancelled { self.setFullScreen(true) } }
        }

        func playerViewController(_ controller: AVPlayerViewController,
                                  willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator) {
            let playing = controller.player?.rate != 0
            coordinator.animate(alongsideTransition: nil) {
                if $0.isCancelled { return }
                self.setFullScreen(false)
                if playing { controller.player?.play() }  // iOS는 전체 화면을 나올 때 재생을 멈춘다
            }
        }
    }
}

/// 영상 위의 글자: 아래에 자막, 가운데에 재생 상태, 왼쪽 위에 자막에 대한 안내
private final class Overlay: UIView {
    private let caption = BoxedLabel(), status = BoxedLabel(), notice = BoxedLabel()
    private var watches: [AnyCancellable] = []
    private var covered = (left: 0.0, bottom: Double.infinity)  // 목록과 자판이 가린 곳 (OVL)

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        for (label, text) in [(caption, Captioner.shared.$caption), (status, Captioner.shared.$status), (notice, Captioner.shared.$notice)] {
            addSubview(label)
            watches.append(text.sink { [weak self, weak label] in
                label?.text = $0
                self?.setNeedsLayout()
            })
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func cover(left: Double, bottom: Double, animated: Bool) {
        if covered == (left, bottom) { return }
        covered = (left, bottom)
        setNeedsLayout()
        if animated { UIView.animate(withDuration: 0.3) { self.layoutIfNeeded() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 세로 전체 화면에서 자막이 영상과 떨어지지 않게 영상이 보이는 곳에 맞춘다.
        // AVPlayerViewController의 videoBounds는 iPad 전체 화면에서 그 전의 값을 준다
        let video = Captioner.shared.player.currentItem?.presentationSize ?? .zero
        let shown = video.width > 0 && video.height > 0 ? AVMakeRect(aspectRatio: video, insideRect: bounds) : bounds
        // 전체 화면에는 목록과 자판이 따라오지 않는다
        let area = Captioner.shared.fullScreen ? shown : uncovered(shown, left: covered.left, bottom: covered.bottom)
        let captionArea = uncovered(area, left: area.minX, bottom: area.maxY - shown.height * 0.05)  // 아래 여백을 뺀 곳
        let size = max(16, shown.height * 0.05)
        caption.font = .systemFont(ofSize: size, weight: .medium)
        status.font = .systemFont(ofSize: 17)
        notice.font = .systemFont(ofSize: 14)
        for label in [caption, status, notice] {
            let limit = CGSize(width: area.width * 0.84, height: captionArea.height)
            let fit = label.sizeThatFits(limit)
            label.bounds.size = CGSize(width: min(fit.width, limit.width).rounded(.up), height: min(fit.height.rounded(.up), limit.height))
            label.isHidden = label.text?.isEmpty ?? true
        }
        caption.center = CGPoint(x: area.midX, y: captionArea.maxY - caption.bounds.height / 2)
        status.center = CGPoint(x: area.midX, y: area.midY)
        notice.center = CGPoint(x: area.minX + 12 + notice.bounds.width / 2, y: area.minY + 12 + notice.bounds.height / 2)
    }
}

/// 기기 볼륨. 화면에 거의 투명하게 둔다
/// ponytail: 볼륨을 바꾸는 공개 API가 없어 MPVolumeView 안의 슬라이더를 움직인다. iOS가 바뀌어 찾지 못하면 볼륨 제스처를 쉰다
struct VolumeView: UIViewRepresentable {
    private(set) static weak var slider: UISlider?
    static var now: Double { Double(AVAudioSession.sharedInstance().outputVolume) }
    static var outputs: [String] { AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid) }

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
        Self.slider = view.subviews.compactMap { $0 as? UISlider }.first
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

/// 어두운 바탕을 깐 글자
final class BoxedLabel: UILabel {
    private let inset = UIEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)

    override init(frame: CGRect) {
        super.init(frame: frame)
        numberOfLines = 0
        textAlignment = .center
        textColor = .white
        backgroundColor = .black.withAlphaComponent(0.6)
        layer.cornerRadius = 6
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: inset)) }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fit = super.sizeThatFits(CGSize(width: size.width - inset.left - inset.right, height: size.height))
        return CGSize(width: fit.width + inset.left + inset.right, height: fit.height + inset.top + inset.bottom)
    }
}
