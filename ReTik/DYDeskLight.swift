import SwiftUI
import UIKit





@MainActor
enum DYDeskLightHub {
    private static let sinks = NSHashTable<DYDeskLightView>.weakObjects()

    static var wanted: Bool { sinks.allObjects.contains { $0.window != nil } }
    static func add(_ v: DYDeskLightView) { sinks.add(v) }
    static func remove(_ v: DYDeskLightView) { sinks.remove(v) }

    static func publish(_ image: CGImage, glow: CGImage?, aspect: CGFloat) {
        for v in sinks.allObjects where v.window != nil { v.show(image, glow: glow, aspect: aspect) }
    }
}







enum DYDeskProjection {
    static let width: CGFloat = 72

    static let spread: CGFloat = 0.25

    static func render(_ src: CIImage, ci: CIContext) -> (image: CGImage, glow: CGImage?)? {
        let k = width / max(src.extent.width, 1)
        let small = src.transformed(by: CGAffineTransform(scaleX: k, y: k))
            .transformed(by: CGAffineTransform(translationX: -src.extent.minX * k, y: -src.extent.minY * k))
        let w = small.extent.width, h = small.extent.height
        guard w > 1, h > 1 else { return nil }

        let flipped = small.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h))

        let lit = flipped.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.9])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.1])

        let mask = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: h), "inputColor0": CIColor.black,
            "inputPoint1": CIVector(x: 0, y: 0), "inputColor1": CIColor.white])?.outputImage?.cropped(to: lit.extent)
        var blurred = lit
        if let mask {
            blurred = lit.clampedToExtent()
                .applyingFilter("CIMaskedVariableBlur", parameters: ["inputMask": mask, "inputRadius": 3.2])
                .cropped(to: lit.extent)
        }

        blurred = blurred.clampedToExtent().applyingGaussianBlur(sigma: 2.4).cropped(to: lit.extent)

        let e = w * 0.12
        if let l = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0), "inputColor0": CIColor.black,
                "inputPoint1": CIVector(x: e, y: 0), "inputColor1": CIColor.white])?.outputImage,
           let r = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: w, y: 0), "inputColor0": CIColor.black,
                "inputPoint1": CIVector(x: w - e, y: 0), "inputColor1": CIColor.white])?.outputImage {
            let edge = l.applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: r]).cropped(to: lit.extent)
            blurred = blurred.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage(color: .black).cropped(to: lit.extent),
                kCIInputMaskImageKey: edge])
        }

        let d = w * spread
        let persp = blurred.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": CIVector(x: 0, y: h), "inputTopRight": CIVector(x: w, y: h),
            "inputBottomLeft": CIVector(x: -d, y: 0), "inputBottomRight": CIVector(x: w + d, y: 0)])
        let rect = CGRect(x: -d, y: 0, width: w + 2 * d, height: h)
        guard let image = ci.createCGImage(persp.cropped(to: rect), from: rect) else { return nil }

        let g = 16 / w
        let tiny = lit.transformed(by: CGAffineTransform(scaleX: g, y: g))
        let glow = ci.createCGImage(tiny.clampedToExtent().applyingGaussianBlur(sigma: 3).cropped(to: tiny.extent), from: tiny.extent)
        return (image, glow)
    }
}

struct DYDeskLight: UIViewRepresentable {

    var top: CGFloat = 0

    var videoHeight: CGFloat = 0
    func makeUIView(context: Context) -> DYDeskLightView { DYDeskLightView() }
    func updateUIView(_ v: DYDeskLightView, context: Context) {
        v.topInset = top; v.videoHeight = videoHeight
    }
}







final class DYDeskLightView: UIView {
    var topInset: CGFloat = 0 { didSet { if topInset != oldValue { setNeedsLayout() } } }
    var videoHeight: CGFloat = 0 { didSet { if videoHeight != oldValue { setNeedsLayout() } } }
    private let glowView = UIImageView()
    private let glowMask = CAGradientLayer()
    private let box = UIView()
    private let imageView = UIImageView()
    private let falloff = CAGradientLayer()
    private var aspect: CGFloat = 16.0 / 9.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        alpha = 0

        glowView.contentMode = .scaleToFill
        glowView.layer.magnificationFilter = .linear
        glowView.alpha = 0.22
        glowMask.startPoint = CGPoint(x: 0.5, y: 0)
        glowMask.endPoint = CGPoint(x: 0.5, y: 1)
        glowMask.colors = [UIColor(white: 1, alpha: 0.9).cgColor,
                           UIColor(white: 1, alpha: 0.45).cgColor,
                           UIColor(white: 1, alpha: 0).cgColor]
        glowMask.locations = [0, 0.45, 1]
        glowView.layer.mask = glowMask
        addSubview(glowView)
        box.clipsToBounds = true
        imageView.contentMode = .scaleToFill
        imageView.layer.magnificationFilter = .linear
        box.addSubview(imageView)
        addSubview(box)

        falloff.startPoint = CGPoint(x: 0.5, y: 0)
        falloff.endPoint = CGPoint(x: 0.5, y: 1)
        falloff.colors = [UIColor(white: 1, alpha: 0).cgColor,
                          UIColor(white: 1, alpha: 0.38).cgColor,
                          UIColor(white: 1, alpha: 0.19).cgColor,
                          UIColor(white: 1, alpha: 0).cgColor]
        falloff.locations = [0, 0.07, 0.5, 1]
        box.layer.mask = falloff
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()

        var w = bounds.width
        if videoHeight > 1, aspect > 0 { w = min(w, videoHeight * aspect) }
        let h = w / max(aspect, 0.1)
        let bw = w * (1 + 2 * DYDeskProjection.spread), bh = h * 1.25
        box.frame = CGRect(x: (bounds.width - bw) / 2, y: topInset + 4, width: bw, height: bh)

        let gw = max(bounds.width, w) * 1.5
        glowView.frame = CGRect(x: (bounds.width - gw) / 2, y: topInset, width: gw, height: max(1, bounds.height - topInset))
        glowMask.frame = glowView.bounds
        imageView.frame = box.bounds
        falloff.frame = box.bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { DYDeskLightHub.add(self) } else { DYDeskLightHub.remove(self); alpha = 0 }
    }

    func show(_ image: CGImage, glow: CGImage?, aspect a: CGFloat) {
        if let glow { glowView.image = UIImage(cgImage: glow) }
        if abs(a - aspect) > 0.01 { aspect = a; setNeedsLayout() }
        imageView.image = UIImage(cgImage: image)
        if alpha == 0 { UIView.animate(withDuration: 0.35) { self.alpha = 1 } }
    }
}

extension View {

    @ViewBuilder

    func dyDeskLight(_ on: Bool, videoHeight: CGFloat = 0) -> some View {
        if on {
            overlay {
                DYDeskLight(videoHeight: videoHeight)
                    .blendMode(.screen)
                    .opacity(0.8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("douyin.comments.deskLight")
            }
        } else {
            self
        }
    }
}
