// Copyright (c) 2026 Youngmin Kim
// SPDX-License-Identifier: MIT

// 자막이 나오는 PiP (LAP). 기본 PiP에는 영상만 나오므로, 영상 프레임에 자막을 그려 PiP 창으로 보낸다.
import AVKit
import Combine
import UIKit

@MainActor
final class PiP: NSObject, @MainActor AVPictureInPictureControllerDelegate, @MainActor AVPictureInPictureSampleBufferPlaybackDelegate {
    static let supported = AVPictureInPictureController.isPictureInPictureSupported()
    private(set) static weak var current: PiP?  // 영상 아래 줄의 버튼이 쓴다

    private final class FrameView: UIView {
        override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    }

    private let captioner = Captioner.shared
    private let view = FrameView()
    private var controller: AVPictureInPictureController!
    private var watches: [AnyCancellable] = []
    private var closeOnReturn = false  // 앱 화면으로 돌아오면 닫는다

    // 그리기. PiP일 때만 한다
    private var timer: Timer?
    private var output: AVPlayerItemVideoOutput?
    private weak var item: AVPlayerItem?
    private var windowHeight = 0.0
    private var shown = ("", 0.0)  // 창에 나온 글자와 그때의 창 높이
    private var drawn: (key: (String, Double, Int, Double), image: CGImage?)?

    private var renderer: AVSampleBufferVideoRenderer { (view.layer as! AVSampleBufferDisplayLayer).sampleBufferRenderer }

    /// area는 AVPlayerViewController의 contentOverlayView
    init?(in area: UIView) {
        guard Self.supported else { return nil }
        super.init()
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.isUserInteractionEnabled = false
        view.backgroundColor = .black  // 앱 안에서 PiP인 동안 iOS가 이 뷰를 앞으로 꺼내 안내를 보여준다. 비치면 영상과 겹친다
        // PiP는 이 뷰의 그림을 창으로 옮긴다. 화면에 없는 뷰면 닫기가 무시되므로, 전체 화면에도 따라가는 곳에 투명하게 둔다.
        // player.view에 두면 전체 화면에서 화면에 없고, 거기서 다른 곳으로 옮기면 전체 화면을 끝낼 수 없다
        view.alpha = 0
        view.frame = area.bounds
        area.addSubview(view)  // PiP인 동안에는 앱의 자막도 가린다
        showBlack()  // 그림이 한 장도 없으면 저절로 시작하지 못한다
        controller = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: view.layer as! AVSampleBufferDisplayLayer, playbackDelegate: self))
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.requiresLinearPlayback = true
        controller.delegate = self
        Self.current = self

        // 재생이 시작된 것을 알리지 않으면 멈춘 것으로 보고 저절로 시작하지 않는다
        let center = NotificationCenter.default
        watches = [
            center.publisher(for: AVPlayer.rateDidChangeNotification).map { _ in }
                .merge(with: captioner.$player.map { _ in }).receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.controller.invalidatePlaybackState() },
            center.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in self?.closeOnReturn = true },
            // willEnterForeground에서 닫으면 무시된다
            center.publisher(for: UIApplication.didBecomeActiveNotification).sink { [weak self] _ in
                if let self, closeOnReturn, captioner.pip { controller.stopPictureInPicture() }
            },
            captioner.$channel.sink { [weak self] in
                if let self, $0 == nil, captioner.pip { controller.stopPictureInPicture() }
            },
        ]
    }

    func toggle() {
        if captioner.pip { controller.stopPictureInPicture() } else { controller.startPictureInPicture() }
    }

    // MARK: 시작과 끝

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        closeOnReturn = UIApplication.shared.applicationState != .active  // 앱을 나가면서 저절로 시작했다
        captioner.pip = true
        captioner.log("PiP 시작")
        shown = ("", 0)
        view.alpha = 1
        timer?.invalidate()
        // CADisplayLink는 앱이 뒤에 있으면 돌지 않는다. common이 아니면 목록을 미는 동안 그림이 멈춘다
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        // 창이 뜨기 전에 앱으로 돌아왔거나 채널을 닫았으면 그때의 닫기는 무시됐다
        if closeOnReturn && UIApplication.shared.applicationState == .active || captioner.channel == nil { controller.stopPictureInPicture() }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) {
        captioner.log("PiP 시작 실패: \(brief(error))")
        end()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        captioner.log("PiP 끝")
        end()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        if let item, let output { item.remove(output) }
        (item, output, drawn) = (nil, nil, nil)
        captioner.pip = false
        view.alpha = 0
        renderer.flush(removingDisplayedImage: true) { [weak self] in
            DispatchQueue.main.async { if let self, self.timer == nil { self.showBlack() } }
        }
    }

    // MARK: PiP 창의 조작

    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        if !playing { captioner.player.pause() } else if captioner.failed { captioner.reconnect() } else { captioner.player.play() }
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)  // 생방송
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { captioner.player.rate == 0 }

    func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        windowHeight = Double(newRenderSize.height)  // 문서에는 픽셀이라고 되어 있지만 포인트로 온다 (두 기기에서 잼)
        captioner.log("PiP 창 \(newRenderSize.width)x\(newRenderSize.height)")
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) { completionHandler() }

    // MARK: 그리기

    private func tick() {
        if controller.isPictureInPictureSuspended { return }
        let now = captioner.player.currentItem, status = captioner.status
        let look = (status.isEmpty ? captioner.caption : status, windowHeight)
        if now !== item {  // 다시 연결하면 항목이 바뀐다
            item = now
            output = now.map { item in
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: Self.attributes)
                item.add(output)
                return output
            }
        }
        let time = output?.itemTime(forHostTime: CACurrentMediaTime()) ?? .invalid
        if let output, output.hasNewPixelBuffer(forItemTime: time), let pixels = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            draw(look.0, top: !status.isEmpty, on: pixels)
            show(pixels)
            shown = look
        } else if !status.isEmpty, look != shown {  // 방송이 끊겨 새 프레임이 없다
            shown = look
            showBlack(status)
        }  // ponytail: 일시정지 중에 자막을 끄면 다시 재생할 때까지 창에 남는다. 거슬리면 자막을 그리기 전의 프레임을 복사해 둔다
    }

    private static let attributes: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
    ]

    private func showBlack(_ text: String = "") {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_32BGRA, Self.attributes as CFDictionary, &pixels)
        guard let pixels else { return }
        draw(text, top: true, on: pixels)
        show(pixels)
    }

    /// 자막은 아래에, 재생 상태는 위에 그린다. 멈춰 있으면 PiP 창의 버튼이 가운데와 위쪽 양 끝을 가린다
    private func draw(_ text: String, top: Bool, on pixels: CVPixelBuffer) {
        if text.isEmpty { return }
        guard CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let image = image(of: top ? String(text.prefix { $0 != "\n" }) : text, limit: top ? 0.64 : 0.9, width: width, height: height) else { return }
        // CGContext의 원점은 왼쪽 아래다
        let y = top ? height - height / 20 - image.height : height / 20
        context.draw(image, in: CGRect(x: (width - image.width) / 2, y: y, width: image.width, height: image.height))
    }

    /// 초당 30번 부르므로 글자나 크기가 바뀔 때만 다시 만든다
    private func image(of text: String, limit: Double, width: Int, height: Int) -> CGImage? {
        let key = (text, limit * Double(width), height, pipFontSize(frame: Double(height), window: windowHeight))
        if let drawn, drawn.key == key { return drawn.image }
        let label = BoxedLabel()
        label.text = text
        label.font = .systemFont(ofSize: key.3, weight: .medium)
        let area = CGSize(width: Double(width) * limit, height: Double(height) * 0.9), fit = label.sizeThatFits(area)
        label.bounds.size = CGSize(width: min(fit.width, area.width).rounded(.up), height: min(fit.height, area.height).rounded(.up))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: label.bounds, format: format).image { label.layer.render(in: $0.cgContext) }.cgImage
        drawn = (key, image)
        return image
    }

    private func show(_ pixels: CVPixelBuffer) {
        guard let format = try? CMVideoFormatDescription(imageBuffer: pixels),
              let sample = try? CMSampleBuffer(imageBuffer: pixels, formatDescription: format,
                                               sampleTiming: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                                                                decodeTimeStamp: .invalid)) else { return }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary]
        attachments?.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
    }
}
