import SwiftUI
import UIKit




@MainActor
final class DYFeedLiveWarm {
    static let shared = DYFeedLiveWarm()


    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                DYFeedLiveWarm.shared.release(reason: "background")
                DYFeedLiveWarm.shared.stopProbe(reason: "background")
            }
        }
    }

    struct Handle {
        let roomID: String
        let controller: VLCPlayerController
        let view: VLCPlayerUIView
    }

    private var warm: Handle?
    private var startedAt: CFTimeInterval = 0
    private var cap: Task<Void, Never>?

    private var muteKeeper: Task<Void, Never>?

    static let maxWarm: TimeInterval = 60


    static let plain = true

    static var allowed: Bool {
        !plain && DYFeedExtras.liveEnabled && !DYStream.saving

            && VLCPlayerCensus.releaseBacklog < 2 && !DYThreadGuard.pressured
    }


    private(set) var frames: [String: UIImage] = [:]
    private var frameAt: [String: Date] = [:]
    private var probe: (roomID: String, controller: VLCPlayerController, view: VLCPlayerUIView, task: Task<Void, Never>)?
    static let frameFresh: TimeInterval = 20
    static let frameShow: TimeInterval = 90

    func frame(for roomID: String) -> UIImage? {
        guard let at = frameAt[roomID], Date().timeIntervalSince(at) < Self.frameShow else { return nil }
        return frames[roomID]
    }

    func captureFrame(next: DYAweme?) {
        guard let live = next?.live, DYFeedExtras.liveEnabled, !DYStream.saving,
              VLCPlayerCensus.releaseBacklog < 2, !DYThreadGuard.pressured else { return }
        if let at = frameAt[live.roomID], Date().timeIntervalSince(at) < Self.frameFresh { return }
        if probe?.roomID == live.roomID { return }
        stopProbe(reason: "switch")
        guard let s = live.room.liveStreams.first, let window = Self.window else { return }
        let c = VLCPlayerController()
        c.outputMuted = true
        let v = VLCPlayerUIView(frame: window.bounds)
        v.controller = c
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.insertSubview(v, at: 0)
        c.boundSurface = v
        c.mediaPlayer.drawable = v
        c.play(url: s.url, headers: DYMedia.liveHeaders, cachingMs: s.cacheMS)
        c.mediaPlayer.audio?.isMuted = true
        let roomID = live.roomID
        let t0 = CACurrentMediaTime()
        let task = Task { @MainActor [weak self] in
            while !Task.isCancelled, CACurrentMediaTime() - t0 < 5 {
                if c.mediaPlayer.hasVideoOut, c.videoSize.width > 0, c.current > 0 { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, let self, self.probe?.controller === c else { return }
            let image = c.mediaPlayer.hasVideoOut && c.videoSize.width > 0 ? await Self.snapshot(c) : nil
            guard self.probe?.controller === c else { return }
            if let image {
                self.frames[roomID] = image
                self.frameAt[roomID] = Date()
                while self.frameAt.count > 8, let oldest = self.frameAt.min(by: { $0.value < $1.value })?.key {
                    self.frameAt[oldest] = nil; self.frames[oldest] = nil
                }
            }
            DYLiveModel.log("DDFEEDLIVE frame room=\(roomID.suffix(6)) ok=\(image != nil ? 1 : 0) after=\(Int((CACurrentMediaTime() - t0) * 1000))ms")
            self.stopProbe(reason: image == nil ? "miss" : "done")
        }
        probe = (roomID, c, v, task)
    }

    func stopProbe(reason: String) {
        guard let p = probe else { return }
        probe = nil
        p.task.cancel()
        Self.dispose(Handle(roomID: p.roomID, controller: p.controller, view: p.view))
    }

    private static let snapshotQueue = DispatchQueue(label: "retik.feed.live.frame", qos: .userInitiated)
    private static func snapshot(_ c: VLCPlayerController) async -> UIImage? {
        guard let mp = c.mediaPlayer else { return nil }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("dd-feed-live-\(UUID().uuidString).png").path
        return await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
            snapshotQueue.async {
                var reason: NSString?
                let ok = DDTryObjC({ mp.saveVideoSnapshot(at: path, withWidth: 720, andHeight: 0) }, &reason)
                let image = ok ? (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap(UIImage.init(data:)).map { $0.preparingForDisplay() ?? $0 } : nil
                try? FileManager.default.removeItem(atPath: path)
                cont.resume(returning: image)
            }
        }
    }




    func update(current: DYAweme?, next: DYAweme?) {
        if Self.plain {
            if let id = current?.live?.roomID, probe?.roomID == id { stopProbe(reason: "current") }
            captureFrame(next: next)
            return
        }
        if let w = warm, w.roomID == current?.live?.roomID { return }
        guard let next, let live = next.live, Self.allowed else { release(reason: "next-not-live"); return }
        if warm?.roomID == live.roomID { return }
        release(reason: "switch")
        let sources = live.room.liveStreams
        guard let s = sources.first, let window = Self.window else { return }
        let c = VLCPlayerController()
        c.outputMuted = false
        let v = VLCPlayerUIView(frame: window.bounds)
        v.controller = c
        v.fillWidth = true
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        window.insertSubview(v, at: 0)
        c.boundSurface = v
        c.mediaPlayer.drawable = v
        c.play(url: s.url, headers: DYMedia.liveHeaders, cachingMs: s.cacheMS)
        c.mediaPlayer.audio?.volume = 0
        warm = Handle(roomID: live.roomID, controller: c, view: v)
        startedAt = CACurrentMediaTime()
        DYLiveModel.log("DDLIVEWARM start room=\(live.roomID.suffix(6)) q=\(s.quality) flv=\(s.isFLV)")
        muteKeeper?.cancel()



        muteKeeper = Task { @MainActor [weak c] in
            let t0 = CACurrentMediaTime()
            while !Task.isCancelled {
                guard let audio = c?.mediaPlayer.audio else { break }
                if audio.volume != 0 { audio.volume = 0 }
                if audio.isMuted { audio.isMuted = false }
                let fast = CACurrentMediaTime() - t0 < 3
                try? await Task.sleep(for: .milliseconds(fast ? 30 : 200))
            }
        }
        cap?.cancel()
        cap = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxWarm))
            guard !Task.isCancelled else { return }
            self?.release(reason: "cap")
        }
    }


    func take(_ roomID: String) -> Handle? {
        guard let h = warm, h.roomID == roomID else { return nil }
        warm = nil
        cap?.cancel(); cap = nil
        muteKeeper?.cancel(); muteKeeper = nil
        let hasFrame = h.controller.videoSize.width > 0
        let st = h.controller.mediaPlayer.media?.statistics
        DYLiveModel.log("DDLIVEWARM audio-at-take dec=\(st?.decodedAudio ?? -1) played=\(st?.playedAudioBuffers ?? -1) lost=\(st?.lostAudioBuffers ?? -1) track=\(h.controller.mediaPlayer.currentAudioTrackIndex) tracks=\(h.controller.mediaPlayer.audioTrackIndexes.count) video=\(st?.decodedVideo ?? -1)")
        DYLiveModel.log("DDLIVEWARM take room=\(roomID.suffix(6)) warmed=\(Int((CACurrentMediaTime() - startedAt) * 1000))ms frame=\(hasFrame) vol=\(h.controller.mediaPlayer.audio?.volume ?? -9) mute=\(h.controller.mediaPlayer.audio?.isMuted == true)")
        return h
    }

    func release(reason: String) {
        cap?.cancel(); cap = nil
        muteKeeper?.cancel(); muteKeeper = nil
        guard let h = warm else { return }
        warm = nil
        DYLiveModel.log("DDLIVEWARM drop room=\(h.roomID.suffix(6)) reason=\(reason) after=\(Int((CACurrentMediaTime() - startedAt) * 1000))ms")
        Self.dispose(h)
    }





    static func dispose(_ h: Handle) {
        h.controller.onError = nil
        h.controller.stop()
        DDAudioSessionGate.noteVLCStopping()
        h.view.removeFromSuperview()
        retired.append(h)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            if let i = retired.firstIndex(where: { $0.controller === h.controller }) { retired.remove(at: i) }
        }
    }
    private static var retired: [Handle] = []


    static let stopDelay: TimeInterval = 0.6
    private static var pendingStops: [ObjectIdentifier: DispatchWorkItem] = [:]
    private static var lingering: [VLCPlayerController] = []


    static func disposeLater(_ h: Handle) {
        h.controller.onError = nil
        silenceNow(h.controller)
        DispatchQueue.main.asyncAfter(deadline: .now() + stopDelay) { dispose(h) }
    }


    static func stopLater(_ c: VLCPlayerController) {
        c.onError = nil
        if plain {
            c.stop()
            DDAudioSessionGate.noteVLCStopping()
            lingering.append(c)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { lingering.removeAll { $0 === c } }
            return
        }
        silenceNow(c)
        let key = ObjectIdentifier(c)
        pendingStops[key]?.cancel()
        let work = DispatchWorkItem {
            pendingStops[key] = nil
            c.stop()
            DDAudioSessionGate.noteVLCStopping()
            lingering.append(c)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { lingering.removeAll { $0 === c } }
        }
        pendingStops[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + stopDelay, execute: work)
    }



    static func silenceNow(_ c: VLCPlayerController) {
        c.mediaPlayer.audio?.volume = 0
        c.mediaPlayer.audio?.isMuted = true
        DYLiveModel.log("DDLIVEAUDIO leave-mute vol=\(c.mediaPlayer.audio?.volume ?? -9) mute=\(c.mediaPlayer.audio?.isMuted == true ? 1 : 0)")
    }


    static func cancelPendingStop(_ c: VLCPlayerController) {
        pendingStops.removeValue(forKey: ObjectIdentifier(c))?.cancel()
    }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
    }
}


struct DYWarmLiveSurface: UIViewRepresentable {
    let view: VLCPlayerUIView
    var alwaysFill = false
    func makeUIView(context: Context) -> UIView {
        view.alwaysFill = alwaysFill
        let box = UIView()
        box.backgroundColor = .clear
        box.clipsToBounds = true
        view.removeFromSuperview()
        view.frame = box.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        box.addSubview(view)
        return box
    }
    func updateUIView(_ box: UIView, context: Context) {
        if view.superview !== box {
            view.removeFromSuperview(); view.frame = box.bounds; box.addSubview(view)
        }
        view.alwaysFill = alwaysFill
        view.applyFill()
    }
}


struct DYFeedLiveVideo: View {
    @ObservedObject var controller: VLCPlayerController
    let warmView: VLCPlayerUIView?
    let portrait: Bool
    let onFirstFrame: () -> Void
    var body: some View {


        GeometryReader { g in
            let vs = controller.videoSize
            let fitted = vs.width > 1 && vs.height > 1
                ? DYVideoFit.contentSize(container: g.size, videoAspect: vs.width / vs.height, fillWidth: true)
                : g.size
            Group {
                if let warmView { DYWarmLiveSurface(view: warmView) }
                else { VLCPlayerSurface(controller: controller, fillWidth: true, letterbox: .clear) }
            }
            .frame(width: fitted.width, height: fitted.height)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .opacity(controller.videoSize.width > 0 ? 1 : 0)
        .allowsHitTesting(false)
        .onAppear { if controller.videoSize.width > 0 { onFirstFrame() } }
        .onChange(of: controller.videoSize.width > 0) { _, has in if has { onFirstFrame() } }
    }
}



enum DYFeedLeaving {
    static let name = Notification.Name("DYFeedLeaving")
}
