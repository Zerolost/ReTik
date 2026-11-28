import AVFoundation
import UIKit









@MainActor
final class DDFirstFrameWatch {

    static let fallbackAfter: TimeInterval = 0.8

    static let playingGrace: TimeInterval = 0.4

    static let minBuffered: Double = 0.5

    static let giveUpAfter: TimeInterval = 20

    struct Context {
        let player: AVPlayer

        let eligible: () -> Bool

        let layerShown: () -> Bool
        let log: (String) -> Void
        let fallback: (Int) -> Void
    }

    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
    private weak var attachedItem: AVPlayerItem?
    private var link: CADisplayLink?
    private var ctx: Context?
    private(set) var startedAt: Date?
    private var playingSince: Date?
    private var startPosition: Double = 0
    private var reportedLayerOnly = false


    func attach(_ item: AVPlayerItem?) {
        guard let item, attachedItem !== item else { return }
        detach()
        item.add(output)
        attachedItem = item
    }


    func detach() {
        stop()
        attachedItem?.remove(output)
        attachedItem = nil
    }

    func begin(_ c: Context) {
        stop()
        guard let item = c.player.currentItem else { return }
        attach(item)
        ctx = c
        startedAt = Date()
        playingSince = nil
        startPosition = c.player.currentTime().seconds
        reportedLayerOnly = false
        let l = CADisplayLink(target: DDFirstFrameTick(self), selector: #selector(DDFirstFrameTick.tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() {
        link?.invalidate(); link = nil
        ctx = nil
    }

    private func hasFrame(_ item: AVPlayerItem) -> Bool {
        let t = output.itemTime(forHostTime: CACurrentMediaTime())
        if output.hasNewPixelBuffer(forItemTime: t), output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) != nil { return true }
        let now = item.currentTime()
        return output.hasNewPixelBuffer(forItemTime: now) && output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil) != nil
    }

    fileprivate func tick() {
        guard let c = ctx, let t0 = startedAt else { stop(); return }
        let p = c.player
        let elapsed = Date().timeIntervalSince(t0)
        let ms = Int(elapsed * 1000)
        guard let item = p.currentItem, item === attachedItem, c.eligible() else {
            if elapsed > 0.3 { c.log("ms=\(ms) fallback=none why=left") }
            stop(); return
        }
        if hasFrame(item) {
            c.log("ms=\(ms) fallback=av")
            stop(); return
        }
        if elapsed > Self.giveUpAfter {
            c.log("ms=-1 fallback=none why=timeout st=\(item.status.rawValue) tcs=\(p.timeControlStatus.rawValue) layer=\(c.layerShown())")
            stop(); return
        }

        if c.layerShown() {
            if elapsed > 3, !reportedLayerOnly { reportedLayerOnly = true; c.log("ms=-1 fallback=none why=layer-only") }
            return
        }
        guard UIApplication.shared.applicationState == .active else { return }

        guard item.status == .readyToPlay else { playingSince = nil; return }
        let pos = p.currentTime().seconds
        let moving = p.timeControlStatus == .playing || (pos.isFinite && pos > startPosition + 0.1)
        guard moving else { playingSince = nil; return }
        if playingSince == nil { playingSince = Date() }
        guard elapsed >= Self.fallbackAfter,
              let since = playingSince, Date().timeIntervalSince(since) >= Self.playingGrace,
              DYPlaybackTelemetry.bufferedAhead(p) >= Self.minBuffered || pos > startPosition + 0.3,
              item.tracks.contains(where: { $0.assetTrack?.mediaType == .video }) else { return }
        stop()
        c.fallback(ms)
    }
}


private final class DDFirstFrameTick: NSObject {
    weak var watch: DDFirstFrameWatch?
    init(_ w: DDFirstFrameWatch) { watch = w }
    @MainActor @objc func tick() { watch?.tick() }
}
