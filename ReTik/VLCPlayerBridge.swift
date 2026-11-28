import SwiftUI
import AVKit
import AVFoundation

import VLCKitSPM



struct VLCPlayerSurface: UIViewRepresentable {
    let controller: VLCPlayerController
    var fillWidth: Bool = true
    var letterbox: UIColor? = nil
    var alwaysFill: Bool = false
    func makeUIView(context: Context) -> VLCPlayerUIView {
        let v = VLCPlayerUIView()
        v.controller = controller
        v.fillWidth = fillWidth
        v.alwaysFill = alwaysFill
        v.backgroundColor = letterbox ?? .black
        controller.boundSurface = v
        guard !controller.blocksSurfaceAttachment else { return v }
        controller.mediaPlayer.drawable = v
        controller.drawableAttached()
        return v
    }

    static func dismantleUIView(_ uiView: VLCPlayerUIView, coordinator: ()) {
        if let c = uiView.controller, c.mediaPlayer.drawable as? UIView === uiView { c.mediaPlayer.drawable = nil }
        if uiView.controller?.boundSurface === uiView { uiView.controller?.boundSurface = nil }
    }
    func updateUIView(_ uiView: VLCPlayerUIView, context: Context) {


        controller.boundSurface = uiView
        guard !controller.blocksSurfaceAttachment else { return }
        if controller.mediaPlayer.drawable == nil {
            controller.mediaPlayer.drawable = uiView
            controller.drawableAttached()
        }
        uiView.controller = controller
        uiView.fillWidth = fillWidth
        uiView.alwaysFill = alwaysFill
        uiView.backgroundColor = letterbox ?? .black
        uiView.applyFill()
    }
}

final class VLCPlayerUIView: UIView {
    weak var controller: VLCPlayerController?
    var fillWidth = true
    var alwaysFill = false { didSet { if alwaysFill != oldValue { applyFill() } } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }


    override func layoutSubviews() {
        super.layoutSubviews()
        applyFill()
    }
    func applyFill() {
        guard let mp = controller?.mediaPlayer, bounds.width > 1, bounds.height > 1 else { return }
        let vs = mp.videoSize


        if !CATransform3DIsIdentity(layer.transform) { layer.transform = CATransform3DIdentity }
        guard vs.width > 1, vs.height > 1 else { layer.sublayerTransform = CATransform3DIdentity; return }


        let video = vs.width / vs.height, screen = bounds.width / bounds.height

        let s = alwaysFill ? CGFloat(max(screen / video, video / screen))
            : DYVideoFit.vlcScale(fillWidth: fillWidth, videoAspect: video, screenAspect: screen)
        let t = CATransform3DMakeScale(s, s, 1)
        if !CATransform3DEqualToTransform(layer.sublayerTransform, t) { layer.sublayerTransform = t }
    }
}



@MainActor
final class VLCPlayerController: NSObject, VLCMediaPlayerDelegate, ObservableObject {

    private(set) var mediaPlayer: VLCMediaPlayer!
    @Published var current: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying = false
    @Published var videoSize: CGSize = .zero

    var onProgress: ((Double) -> Void)?
    var onVideoSize: ((CGSize) -> Void)?
    var onEnd: (() -> Void)?
    var onError: (() -> Void)?
    private var seekTarget: Double?
    private var lastReported: Double = 0
    private var pendingURL: URL?
    private var pendingAutoplay = false

    var outputMuted = false

    private var restoreAudio = false
    private var audioReopenID = 0

    weak var boundSurface: UIView?

    var onMediaAssigned: (() -> Void)?

    private let callbackEpoch = VLCCallbackEpoch()

    private let advanceClock = VLCAdvanceClock()

    private let activePlayer = VLCActivePlayer()
    private var replacementToken = 0
    private var replacement: VLCReplacement?
    private var stopInFlight = false
    private var stopWait: Task<Void, Never>?

    private var replayIfStopped: VLCReplacement?

    private var pendingStartEpoch: Int?

    private var pendingOwned: VLCReplacement?




    deinit {
        guard let player = mediaPlayer else { return }


        activePlayer.suspendAcceptance()
        player.delegate = nil
        player.drawable = nil
        let release = VLCPlayerRelease()
        release.player = player
        mediaPlayer = nil
        let done = VLCReleaseFlag()
        VLCPlayerCensus.releaseStarted()
        DispatchQueue.global(qos: .utility).async {
            release.player = nil
            done.set()
            VLCPlayerCensus.releaseFinished()
        }

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
            if !done.isSet { DYLiveModel.log("DDVLCRELEASE stuck>3s（VLC 线程卡在停播，已在后台释放，界面不受影响）") }
        }
    }

    override init() {
        let player = Self.makePlayer()
        mediaPlayer = player
        super.init()
        activePlayer.adopt(player, armStaleLog: false)
        mediaPlayer.delegate = self
        mediaPlayer.scaleFactor = 0
    }


    var onInterruptionPlayerReady: (() -> Void)?
    var onInterruptionRebuildFailed: (() -> Void)?
    private var interruptionRebuild = false
    private var handoffInFlight = false
    private var handoffID = 0
    var blocksSurfaceAttachment: Bool { handoffInFlight }

    func rebuildPlayerAfterInterruption() {
        guard !interruptionRebuild, !handoffInFlight else { return }
        interruptionRebuild = true
        callbackEpoch.bump()
        replacementToken += 1
        stopWait?.cancel()
        stopWait = nil
        replacement = nil
        replayIfStopped = nil
        pendingStartEpoch = nil
        pendingOwned = nil
        pendingURL = nil
        pendingAutoplay = false
        restoreAudio = false
        audioReopenID &+= 1
        isPlaying = false
        #if DEBUG
        ddWrite("DDLIVE_TRACE PLAYER-REBUILD epoch=\(callbackEpoch.current)")
        #endif
        if mediaPlayer.media == nil || mediaPlayer.state == .stopped {
            Task { @MainActor in self.installFreshPlayer() }
            return
        }
        stopInFlight = true
        mediaPlayer.stop()
        let epoch = callbackEpoch.current
        let limit = DYLivePlaybackGate.stopCompletionLimit
        stopWait = Task { @MainActor in
            try? await Task.sleep(for: .seconds(limit))
            guard interruptionRebuild, epoch == callbackEpoch.current else { return }
            interruptionRebuild = false
            stopInFlight = false
            #if DEBUG
            ddWrite("DDLIVE_TRACE PLAYER-REBUILD-FAILED")
            #endif
            let failed = onInterruptionRebuildFailed
            onInterruptionPlayerReady = nil
            onInterruptionRebuildFailed = nil
            failed?()
        }
    }

    func cancelInterruptionRebuild() {
        interruptionRebuild = false
        handoffInFlight = false
        handoffID &+= 1
        onInterruptionPlayerReady = nil
        onInterruptionRebuildFailed = nil
    }



    private func installFreshPlayer() {
        guard interruptionRebuild, !handoffInFlight else { return }
        interruptionRebuild = false
        handoffInFlight = true
        stopWait?.cancel()
        stopWait = nil
        stopInFlight = false
        activePlayer.suspendAcceptance()
        let retired: VLCMediaPlayer = mediaPlayer
        retired.delegate = nil
        retired.drawable = nil
        handoffID &+= 1
        let id = handoffID
        let release = VLCPlayerRelease()
        release.player = retired
        let player = Self.makePlayer()
        mediaPlayer = player
        activePlayer.adopt(player, armStaleLog: true)
        player.delegate = self
        player.scaleFactor = 0
        #if DEBUG
        ddWrite("DDLIVE_TRACE PLAYER-RETIRED")
        #endif
        VLCPlayerCensus.releaseStarted()
        DispatchQueue.global(qos: .userInitiated).async {
            release.player = nil
            VLCPlayerCensus.releaseFinished()
        }
        Task { @MainActor in
            self.completeHandoff(id: id, player: player)
        }
    }


    private func completeHandoff(id: Int, player: VLCMediaPlayer) {
        guard handoffInFlight, id == handoffID, mediaPlayer === player else { return }
        if let surface = boundSurface, surface.window != nil {
            player.drawable = surface
        }
        handoffInFlight = false
        #if DEBUG
        ddWrite("DDLIVE_TRACE PLAYER-NEW drawable=\(player.drawable == nil ? 0 : 1) epoch=\(callbackEpoch.current)")
        #endif
        let ready = onInterruptionPlayerReady
        onInterruptionPlayerReady = nil
        onInterruptionRebuildFailed = nil
        Task { @MainActor in
            guard self.handoffID == id, self.mediaPlayer === player, !self.handoffInFlight, !self.interruptionRebuild else { return }
            ready?()
        }
    }

    private static func makePlayer() -> VLCMediaPlayer {
        VLCPlayerCensus.created()

        let options: [String] = [
            "--codec=videotoolbox,avcodec",
            "--avcodec-hw=videotoolbox",
            "--network-caching=1500",
            "--file-caching=1500",
            "--clock-jitter=0",
            "--clock-synchro=0"


        ]

        return VLCMediaPlayer(library: VLCPlayerCensus.library(options))
    }



    func play(url: URL, autoplay: Bool = true, headers: [String: String] = [:], cachingMs: Int32 = 1500, replacementOwner: Int? = nil) {
        if handoffInFlight || interruptionRebuild { return }
        callbackEpoch.bump()
        let epoch = callbackEpoch.current
        pendingStartEpoch = nil
        replayIfStopped = nil
        pendingOwned = replacementOwner.map { VLCReplacement(url: url, headers: headers, cachingMs: cachingMs, token: $0) }


        let deferStart = autoplay && [.stopped, .ended, .error].contains(mediaPlayer.state)
        if deferStart { pendingStartEpoch = epoch }
        let media = VLCMedia(url: url)

        if let ua = headers["User-Agent"] { media.addOption(":http-user-agent=\(ua)") }
        if let ref = headers["Referer"] { media.addOption(":http-referrer=\(ref)") }

        media.addOption(":avcodec-hw=videotoolbox")
        media.addOption(":codec=videotoolbox,avcodec")
        media.addOption(":network-caching=\(cachingMs)")
        media.addOption(":live-caching=\(cachingMs)")

        lastReported = 0; seekTarget = nil; current = 0; duration = 0; videoSize = .zero
        mediaPlayer.media = media
        pendingURL = url
        pendingAutoplay = autoplay
        isPlaying = autoplay
        mediaPlayer.audio?.isMuted = outputMuted
        if mediaPlayer.drawable == nil, let surface = boundSurface, surface.window != nil {
            mediaPlayer.drawable = surface
        }


        if mediaPlayer.drawable != nil, autoplay {
            pendingURL = nil
            if deferStart {
                let owner = replacementOwner
                #if DEBUG
                ddWrite("DDLIVE_TRACE START-SCHEDULED epoch=\(epoch) token=\(replacementToken) state=\(mediaPlayer.state.rawValue)")
                #endif
                Task { @MainActor in
                    #if DEBUG
                    ddWrite("DDLIVE_TRACE START-ENTERED epoch=\(epoch) now=\(callbackEpoch.current) pending=\(pendingStartEpoch ?? -1) token=\(owner ?? -1) current=\(replacementToken)")
                    #endif
                    if pendingStartEpoch != epoch {
                        #if DEBUG
                        ddWrite("DDLIVE_TRACE START-REJECTED category=pending-start epoch=\(epoch) pending=\(pendingStartEpoch ?? -1)")
                        #endif
                        return
                    }
                    if epoch != callbackEpoch.current {
                        #if DEBUG
                        ddWrite("DDLIVE_TRACE START-REJECTED category=callback-epoch epoch=\(epoch) now=\(callbackEpoch.current)")
                        #endif
                        return
                    }
                    if let owner, owner != replacementToken {
                        #if DEBUG
                        ddWrite("DDLIVE_TRACE START-REJECTED category=replacement-token token=\(owner) current=\(replacementToken)")
                        #endif
                        return
                    }
                    pendingStartEpoch = nil
                    commitOwnedPlay(path: "deferred")
                }
            } else {
                pendingStartEpoch = nil
                commitOwnedPlay(path: "sync")
            }
        } else if deferStart {
            pendingStartEpoch = nil
            #if DEBUG
            ddWrite("DDLIVE_TRACE START-REJECTED category=other epoch=\(epoch) token=\(replacementToken)")
            #endif
        }
        onMediaAssigned?()
    }


    private func commitOwnedPlay(path: String = "sync") {
        callbackEpoch.bump()
        if let owned = pendingOwned, owned.token == replacementToken {
            replayIfStopped = owned
        }
        isPlaying = true
        #if DEBUG
        let before = mediaPlayer.state.rawValue
        ddWrite("DDLIVE_TRACE PLAY-INVOKED path=\(path) epoch=\(callbackEpoch.current) token=\(replacementToken) before=\(before)")
        #else
        _ = path
        #endif
        mediaPlayer.play()
        #if DEBUG
        ddWrite("DDLIVE_TRACE PLAY-RETURNED path=\(path) epoch=\(callbackEpoch.current) token=\(replacementToken) before=\(before) after=\(mediaPlayer.state.rawValue)")
        #endif
    }


    func replace(url: URL, headers: [String: String] = [:], cachingMs: Int32 = 1500) {
        if handoffInFlight || interruptionRebuild { return }
        replacementToken += 1
        replayIfStopped = nil
        pendingStartEpoch = nil
        pendingOwned = nil
        let job = VLCReplacement(url: url, headers: headers, cachingMs: cachingMs, token: replacementToken)
        let step = DYLivePlaybackGate.mediaReplacement(state: gateState(), stopInFlight: stopInFlight)
        #if DEBUG
        ddWrite("DDLIVE_TRACE replace step=\(step == .assignNow ? "assign" : "wait") inflight=\(stopInFlight ? 1 : 0)")
        #endif
        if step == .assignNow {
            stopWait?.cancel()
            stopWait = nil
            replacement = nil
            stopInFlight = false
            play(url: url, headers: headers, cachingMs: cachingMs, replacementOwner: job.token)
            return
        }
        replacement = job
        if stopInFlight {
            armStopDeadline(token: job.token)
            return
        }
        beginStop()
    }



    func reopenAudioOutput() {
        outputMuted = false
        restoreAudio = true
        var track = mediaPlayer.currentAudioTrackIndex
        if track < 0 {
            for item in mediaPlayer.audioTrackIndexes {
                let number = (item as? NSNumber)?.intValue ?? -1
                if number >= 0 { track = Int32(number); break }
            }
        }
        let before = track
        let trackCount = mediaPlayer.audioTrackIndexes.count
        guard track >= 0 else {
            applyRestoredAudioIfNeeded()
            #if DEBUG
            ddWrite("DDLIVE_TRACE audio-track before=\(before) count=\(trackCount) after=-1 mute=\(mediaPlayer.audio?.isMuted == true ? 1 : 0)")
            #endif
            return
        }
        audioReopenID &+= 1
        let token = audioReopenID
        mediaPlayer.currentAudioTrackIndex = -1
        Task { @MainActor in
            guard token == audioReopenID else { return }
            mediaPlayer.currentAudioTrackIndex = track
            applyRestoredAudioIfNeeded()
            #if DEBUG
            let mute = mediaPlayer.audio?.isMuted == true
            ddWrite("DDLIVE_TRACE audio-track before=\(before) count=\(trackCount) after=\(mediaPlayer.currentAudioTrackIndex) mute=\(mute ? 1 : 0)")
            #endif
        }
    }


    private func applyRestoredAudioIfNeeded() {
        guard restoreAudio else { return }
        if outputMuted {
            restoreAudio = false
            return
        }
        let audio = mediaPlayer.audio
        audio?.volume = 100
        audio?.isMuted = false
        if audio?.isMuted == false { restoreAudio = false }
    }


    var lastAdvanceAge: TimeInterval? { advanceClock.age }

    private func gateState() -> DYLivePlaybackGate.PlayerState {
        guard mediaPlayer.media != nil else { return .empty }
        switch mediaPlayer.state {
        case .opening, .esAdded: return .opening
        case .buffering: return .buffering
        case .playing: return .playing
        case .paused: return .paused
        case .stopped: return .stopped
        case .ended, .error: return .failed
        @unknown default: return .failed
        }
    }

    private func beginStop() {
        callbackEpoch.bump()
        pendingStartEpoch = nil
        replayIfStopped = nil
        pendingOwned = nil
        pendingURL = nil
        pendingAutoplay = false
        isPlaying = false
        let idle = mediaPlayer.media == nil || [.stopped, .ended].contains(mediaPlayer.state)
        if idle {
            stopInFlight = false
            finishStopAndReplace()
            return
        }
        stopInFlight = true
        mediaPlayer.stop()
        if let token = replacement?.token { armStopDeadline(token: token) }
    }

    private func armStopDeadline(token: Int) {
        stopWait?.cancel()
        let limit = DYLivePlaybackGate.stopCompletionLimit
        stopWait = Task { @MainActor in
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled else { return }
            let pending = replacement?.token == token
            guard DYLivePlaybackGate.shouldForceAssign(stopInFlight: stopInFlight, hasPending: pending, waited: limit) else { return }
            #if DEBUG
            ddWrite("DDLIVE_TRACE stop-timeout")
            #endif
            finishStopAndReplace(fromTimeout: true)
        }
    }

    private func finishStopAndReplace(fromTimeout: Bool = false) {
        stopWait?.cancel()
        stopWait = nil
        stopInFlight = false
        guard let job = replacement else { return }
        guard job.token == replacementToken else {
            #if DEBUG
            ddWrite("DDLIVE_TRACE START-REJECTED category=replacement-token epoch=\(callbackEpoch.current) token=\(job.token) current=\(replacementToken)")
            #endif
            replacement = nil
            return
        }
        replacement = nil
        let token = job.token

        Task { @MainActor in
            if token != replacementToken || replacement != nil || stopInFlight {
                #if DEBUG
                let category = token != replacementToken ? "replacement-token" : (stopInFlight ? "stop-in-flight" : "other")
                ddWrite("DDLIVE_TRACE START-REJECTED category=\(category) epoch=\(callbackEpoch.current) token=\(token) current=\(replacementToken)")
                #endif
                return
            }
            play(url: job.url, headers: job.headers, cachingMs: job.cachingMs, replacementOwner: token)
            #if DEBUG
            ddWrite("DDLIVE_TRACE media-assigned timeout=\(fromTimeout ? 1 : 0) drawable=\(mediaPlayer.drawable == nil ? 0 : 1)")
            #else
            _ = fromTimeout
            #endif
        }
    }

    private func replayStoppedMediaIfNeeded() {
        guard let job = replayIfStopped else { return }
        let kind: DYLivePlaybackGate.LateStopKind
        switch mediaPlayer.state {
        case .stopped: kind = .stopped
        case .error: kind = .error
        case .ended: kind = .ended
        default:
            replayIfStopped = nil
            return
        }
        guard DYLivePlaybackGate.acceptsLateReplay(replayToken: job.token, currentToken: replacementToken, kind: kind) else {
            replayIfStopped = nil
            return
        }
        replayIfStopped = nil
        pendingOwned = nil
        play(url: job.url, headers: job.headers, cachingMs: job.cachingMs)
        #if DEBUG
        ddWrite("DDLIVE_TRACE late-stop-replay")
        #endif
    }



    func drawableAttached() {
        if handoffInFlight || interruptionRebuild { return }
        guard DYLivePlaybackGate.surfaceMayStart(
            stopInFlight: stopInFlight,
            ownedStartPending: pendingStartEpoch != nil,
            waitingForSurface: pendingURL != nil,
            playingIntent: isPlaying,
            state: gateState()) else { return }
        if pendingURL != nil {
            pendingURL = nil
            guard pendingAutoplay else { return }
            commitOwnedPlay(path: "surface")
        } else {

            #if DEBUG
            let before = mediaPlayer.state.rawValue
            ddWrite("DDLIVE_TRACE PLAY-INVOKED path=reattach epoch=\(callbackEpoch.current) token=\(replacementToken) before=\(before)")
            #endif
            mediaPlayer.play()
            #if DEBUG
            ddWrite("DDLIVE_TRACE PLAY-RETURNED path=reattach epoch=\(callbackEpoch.current) token=\(replacementToken) before=\(before) after=\(mediaPlayer.state.rawValue)")
            #endif
        }
    }

    func pause() {
        pendingStartEpoch = nil
        replayIfStopped = nil
        pendingOwned = nil
        pendingAutoplay = false
        mediaPlayer.pause()
        isPlaying = false
    }


    func resume() {
        pendingAutoplay = true
        isPlaying = true
        guard mediaPlayer.drawable != nil else { return }
        mediaPlayer.play()
    }

    func togglePlay() {
        if mediaPlayer.isPlaying {
            mediaPlayer.pause()
            isPlaying = false
        } else {
            mediaPlayer.play()
            isPlaying = true
        }
    }


    func setKnownDuration(_ d: Double) {
        if duration <= 0, d > 0 { duration = d }
    }

    func seekTo(_ pos: Double) {
        seekTarget = pos
        current = pos
        let wasPlaying = mediaPlayer.isPlaying
        if duration > 0 {
            mediaPlayer.position = Float(max(0, min(1, pos / duration)))
        } else {

            mediaPlayer.time = VLCTime(int: Int32(pos * 1000))
        }
        if wasPlaying { mediaPlayer.play() }
    }

    func setRate(_ rate: Float) {
        mediaPlayer.rate = rate
    }

    func stop() {
        replacementToken += 1
        replacement = nil
        beginStop()
    }

    private nonisolated func noteStaleCallback() {
        guard activePlayer.consumeStaleLog() else { return }
        #if DEBUG
        ddWrite("DDLIVE_TRACE STALE-CALLBACK rejected")
        #endif
    }


    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        let source = aNotification.object as AnyObject?
        guard activePlayer.accepts(source) else {
            noteStaleCallback()
            return
        }
        let epoch = callbackEpoch.current
        advanceClock.stamp()


        let weakSource = VLCWeakBox(source)
        Task { @MainActor in
            guard epoch == callbackEpoch.current, activePlayer.accepts(weakSource.object), mediaPlayer.isPlaying else { return }
            publishAcceptedVideoSize(epoch: epoch)
            applyRestoredAudioIfNeeded()
            let raw = Double(mediaPlayer.time.intValue) / 1000.0
            let dur = mediaPlayer.media?.length.intValue ?? 0
            if dur > 0 { duration = Double(dur) / 1000.0 }


            if let target = seekTarget {
                if abs(raw - target) < 2.0 { seekTarget = nil }
                else { return }
            }


            if raw < lastReported - 1.0 { return }
            lastReported = raw
            current = raw
            onProgress?(raw)
        }
    }

    private func publishAcceptedVideoSize(epoch: Int) {
        let sample = mediaPlayer.videoSize
        guard let next = DYLiveAdaptiveLayoutEngine.acceptedSize(
            current: videoSize,
            sample: sample,
            generation: epoch,
            callbackGeneration: callbackEpoch.current,
            playerIsCurrent: true) else { return }
        videoSize = next
        onVideoSize?(next)
    }

    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        let source = aNotification.object as AnyObject?
        guard activePlayer.accepts(source) else {
            noteStaleCallback()
            return
        }
        let epoch = callbackEpoch.current
        let weakSource = VLCWeakBox(source)
        Task { @MainActor in
            guard epoch == callbackEpoch.current, activePlayer.accepts(weakSource.object) else { return }
            let state = mediaPlayer.state
            switch state {
            case .opening, .buffering:
                replayIfStopped = nil
                pendingOwned = nil
            case .playing:
                replayIfStopped = nil
                pendingOwned = nil
                isPlaying = true
                applyRestoredAudioIfNeeded()
                publishAcceptedVideoSize(epoch: epoch)
            case .paused:
                isPlaying = false
            case .ended:
                isPlaying = false
                replayIfStopped = nil
                pendingOwned = nil
                onEnd?()
            case .error:
                isPlaying = false
                if stopInFlight || replacement != nil {
                    finishStopAndReplace()
                } else if pendingStartEpoch != nil {
                    break
                } else if replayIfStopped != nil {
                    replayStoppedMediaIfNeeded()
                } else {
                    onError?()
                }
            case .stopped:
                isPlaying = false
                if interruptionRebuild {
                    Task { @MainActor in installFreshPlayer() }
                } else if stopInFlight || replacement != nil {
                    finishStopAndReplace()
                } else if pendingStartEpoch != nil {
                    break
                } else {
                    replayStoppedMediaIfNeeded()
                }
            case .esAdded:
                applyRestoredAudioIfNeeded()
                publishAcceptedVideoSize(epoch: epoch)
            default:
                break
            }
            #if DEBUG
            ddWrite("DDLIVE_TRACE vlc-state=\(state.rawValue) inflight=\(stopInFlight ? 1 : 0) pending=\(replacement == nil ? 0 : 1)")
            #endif
        }
    }
}

private final class VLCReleaseFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

private final class VLCWeakBox: @unchecked Sendable {
    weak var object: AnyObject?
    init(_ object: AnyObject?) { self.object = object }
}

private final class VLCPlayerRelease: @unchecked Sendable {
    var player: VLCMediaPlayer?
}

private struct VLCReplacement {
    let url: URL
    let headers: [String: String]
    let cachingMs: Int32
    let token: Int
}


private final class VLCActivePlayer: @unchecked Sendable {
    private let lock = NSLock()
    private var player: VLCMediaPlayer?
    private var staleArmed = false
    func adopt(_ player: VLCMediaPlayer, armStaleLog: Bool) {
        lock.lock()
        self.player = player
        if armStaleLog { staleArmed = true }
        lock.unlock()
    }
    func suspendAcceptance() {
        lock.lock()
        player = nil
        staleArmed = true
        lock.unlock()
    }
    func accepts(_ object: AnyObject?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return object != nil && object === player
    }
    func consumeStaleLog() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard staleArmed else { return false }
        staleArmed = false
        return true
    }
}


private final class VLCAdvanceClock: @unchecked Sendable {
    private let lock = NSLock()
    private var stampedAt: Date?
    func stamp() {
        lock.lock(); stampedAt = Date(); lock.unlock()
    }
    var age: TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        guard let stampedAt else { return nil }
        return Date().timeIntervalSince(stampedAt)
    }
}


private final class VLCCallbackEpoch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func bump() {
        lock.lock(); value += 1; lock.unlock()
    }
    var current: Int {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}





enum VLCPlayerCensus {
    private static let lock = NSLock()
    private static var shared: VLCLibrary?
    private static var _created = 0
    private static var _releasing = 0
    static func library(_ options: [String]) -> VLCLibrary {
        lock.lock(); defer { lock.unlock() }
        if let shared { return shared }
        let lib = VLCLibrary(options: options)
        shared = lib
        return lib
    }
    static func created() { lock.lock(); _created += 1; lock.unlock() }
    static func releaseStarted() { lock.lock(); _releasing += 1; lock.unlock() }
    static func releaseFinished() { lock.lock(); _releasing -= 1; lock.unlock() }

    static var snapshot: (created: Int, releasing: Int) {
        lock.lock(); defer { lock.unlock() }
        return (_created, _releasing)
    }

    static var releaseBacklog: Int { snapshot.releasing }
}
