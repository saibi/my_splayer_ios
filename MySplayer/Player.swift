// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// 영상과 그 위의 글자. iOS 기본 재생 화면을 쓴다 (PAR).
import AVKit
import Combine
import SwiftUI

/// 전체 화면에서는 SwiftUI가 화면을 갱신하지 않는다. 그래서 글자는 UIKit으로 그리고 값은 Captioner에서 직접 받는다
struct PlayerView: UIViewControllerRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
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
        }
        context.coordinator.playerWatch = Captioner.shared.$player.sink { [weak controller] in controller?.player = $0 }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, @MainActor AVPlayerViewControllerDelegate {
        var playerWatch: AnyCancellable?
        var pip: PiP?

        func playerViewController(_ controller: AVPlayerViewController,
                                  willBeginFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator) {
            coordinator.animate(alongsideTransition: nil) { if !$0.isCancelled { Captioner.shared.fullScreen = true } }
        }

        func playerViewController(_ controller: AVPlayerViewController,
                                  willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator) {
            let playing = controller.player?.rate != 0
            coordinator.animate(alongsideTransition: nil) {
                if $0.isCancelled { return }
                Captioner.shared.fullScreen = false
                if playing { controller.player?.play() }  // iOS는 전체 화면을 나올 때 재생을 멈춘다
            }
        }
    }
}

/// 영상 위의 글자: 아래에 자막, 가운데에 재생 상태, 왼쪽 위에 자막에 대한 안내
private final class Overlay: UIView {
    private let caption = BoxedLabel(), status = BoxedLabel(), notice = BoxedLabel()
    private var watches: [AnyCancellable] = []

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

    override func layoutSubviews() {
        super.layoutSubviews()
        // 세로 전체 화면에서 자막이 영상과 떨어지지 않게 영상이 보이는 곳에 맞춘다.
        // AVPlayerViewController의 videoBounds는 iPad 전체 화면에서 그 전의 값을 준다
        let video = Captioner.shared.player.currentItem?.presentationSize ?? .zero
        let area = video.width > 0 && video.height > 0 ? AVMakeRect(aspectRatio: video, insideRect: bounds) : bounds
        let size = max(16, area.height * 0.05)
        caption.font = .systemFont(ofSize: size, weight: .medium)
        status.font = .systemFont(ofSize: 17)
        notice.font = .systemFont(ofSize: 14)
        for label in [caption, status, notice] {
            let limit = CGSize(width: area.width * 0.84, height: area.height)
            let fit = label.sizeThatFits(limit)
            label.bounds.size = CGSize(width: min(fit.width, limit.width).rounded(.up), height: min(fit.height, limit.height).rounded(.up))
            label.isHidden = label.text?.isEmpty ?? true
        }
        caption.center = CGPoint(x: area.midX, y: area.maxY - area.height * 0.05 - caption.bounds.height / 2)
        status.center = CGPoint(x: area.midX, y: area.midY)
        notice.center = CGPoint(x: area.minX + 12 + notice.bounds.width / 2, y: area.minY + 12 + notice.bounds.height / 2)
    }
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
