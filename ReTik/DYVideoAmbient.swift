import SwiftUI
import AVFoundation
import CoreImage
import UIKit






enum DYVideoAmbient {
    static let key = "douyin_ambient_dim_v1"

    static let onLevel = 70
    static let defaultLevel = onLevel

    static let dim: Double = Double(onLevel) / 100
}

struct DYAmbientBackdrop: UIViewRepresentable {
    let player: AVPlayer
    var active: Bool
    var dim: Double
    var fillWidth: Bool
    func makeUIView(context: Context) -> DYAmbientFrameView { DYAmbientFrameView(player: player) }
    func updateUIView(_ v: DYAmbientFrameView, context: Context) {
        v.player = player
        v.dim = dim
        v.fillWidth = fillWidth
        v.active = active
    }
}

final class DYAmbientFrameView: UIView {
    var player: AVPlayer

    var active = false { didSet { if active != oldValue { updateLink() } } }
    var dim: Double = 0.45 { didSet { dimView.backgroundColor = UIColor.black.withAlphaComponent(dim) } }
    var fillWidth = true
    private let imageView = UIImageView()
    private let dimView = UIView()
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    private weak var attachedItem: AVPlayerItem?
    private var link: CADisplayLink?
    private static let ci = CIContext(options: [.cacheIntermediates: false])
    private static let queue = DispatchQueue(label: "retik.ambient", qos: .utility)

    private var working = false

    init(player: AVPlayer) {
        self.player = player
        super.init(frame: .zero)

        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.layer.magnificationFilter = .linear
        imageView.alpha = 0
        dimView.alpha = 0
        dimView.backgroundColor = UIColor.black.withAlphaComponent(dim)
        addSubview(imageView)
        addSubview(dimView)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { link?.invalidate(); attachedItem?.remove(output) }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        dimView.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachEarly()
        updateLink()
    }




    private func attachEarly() {
        guard window != nil, let item = player.currentItem, attachedItem !== item else { return }
        attachedItem?.remove(output)
        item.add(output)
        attachedItem = item
    }

    private func updateLink() {

        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        if active && window != nil && !hot && !DDPerfExperiment.off("AMBIENT") {
            guard link == nil else { return }
            let l = CADisplayLink(target: DYAmbientTick(self), selector: #selector(DYAmbientTick.tick))


            l.preferredFrameRateRange = CAFrameRateRange(minimum: 4, maximum: 8, preferred: 6)
            l.add(to: .main, forMode: .common)
            link = l
        } else {
            link?.invalidate(); link = nil

            if window == nil { attachedItem?.remove(output); attachedItem = nil }
            else { attachEarly() }
        }
    }


    private var covered: Bool {
        guard let s = player.currentItem?.presentationSize, s.width > 1, s.height > 1,
              bounds.width > 1, bounds.height > 1 else { return false }
        return DYVideoFit.presentation(fillWidth: fillWidth, videoAspect: s.width / s.height,
                                       screenAspect: bounds.width / bounds.height) == .aspectFill
    }

    fileprivate func tick() {

        guard !covered || DYDeskLightHub.wanted, let item = player.currentItem else { return }

        if attachedItem !== item {
            attachedItem?.remove(output)
            item.add(output)
            attachedItem = item
        }
        let t = output.itemTime(forHostTime: CACurrentMediaTime())
        guard !working, output.hasNewPixelBuffer(forItemTime: t),
              let pb = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) else { return }

        working = true
        let desk = DYDeskLightHub.wanted
        Self.queue.async { [weak self] in
            let src = CIImage(cvPixelBuffer: pb)
            let scale = 48 / max(src.extent.width, 1)
            let small = src.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: 3).cropped(to: small.extent)
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.85])
            let cg = Self.ci.createCGImage(blurred, from: small.extent)

            let proj = desk ? DYDeskProjection.render(src, ci: Self.ci) : nil
            let aspect = src.extent.width / max(src.extent.height, 1)
            DispatchQueue.main.async {
                guard let self else { return }
                self.working = false
                if let cg { self.imageView.image = UIImage(cgImage: cg) }
                if let proj { DYDeskLightHub.publish(proj.image, glow: proj.glow, aspect: aspect) }
                if self.imageView.alpha == 0, cg != nil {
                    UIView.animate(withDuration: 0.25) { self.imageView.alpha = 1; self.dimView.alpha = 1 }
                }
            }
        }
    }
}

private final class DYAmbientTick: NSObject {
    weak var view: DYAmbientFrameView?
    init(_ v: DYAmbientFrameView) { view = v }
    @objc func tick() { view?.tick() }
}

