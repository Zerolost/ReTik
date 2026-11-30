
import SwiftUI
import AVFoundation
import MediaPlayer

enum DYPlaybackWarmPolicy {
    static let immediateNextForwardBufferSeconds: TimeInterval = 2
    static let currentPlaybackForwardBufferSeconds: TimeInterval = 0
    static let streamPlayheadReportInterval: TimeInterval = 1
    static let playbackClockInterval: TimeInterval = 0.25
    static let maximumRemoteWarmPlayers = 1

    static func warmPlayerLimit(configuredAhead: Int, maximumTotalPlayers: Int) -> Int {
        max(0, min(max(0, configuredAhead), max(0, maximumTotalPlayers - 1)))
    }

    static func shouldWarmRemote(isImmediateNext: Bool, remoteWarmPlayers: Int,
                                 maximumRemoteWarmPlayers: Int = maximumRemoteWarmPlayers) -> Bool {
        isImmediateNext && remoteWarmPlayers < max(0, maximumRemoteWarmPlayers)
    }

    static func forwardBufferSeconds(isImmediateNext: Bool) -> TimeInterval {
        isImmediateNext ? immediateNextForwardBufferSeconds : 0
    }

    static func shouldReportPlayhead(seconds: Double, lastReported: Double?, force: Bool = false,
                                     minimumInterval: TimeInterval = streamPlayheadReportInterval) -> Bool {
        guard seconds.isFinite, seconds >= 0 else { return false }
        guard !force, let lastReported, lastReported.isFinite else { return true }
        return seconds < lastReported || seconds - lastReported >= max(0, minimumInterval)
    }

    static func shouldReportWaiting(_ waiting: Bool, lastReported: Bool?) -> Bool {
        lastReported != waiting
    }
}

// Plain reference storage: report bookkeeping must not invalidate PlayerPage's
// GeometryReaders/video surfaces every 250ms. The visible progress clock is
// observed separately by DDClockReader.
@MainActor final class DYPlaybackReportState {
    var lastNowPlaying = -10.0
    var lastNowPlayingNote: Double?
    var lastReportedWaiting: Bool?
    var streamPlayheadVideoID: String?
    var lastReportedStreamPlayhead: Double?
    var lastTick = 0.0
}

enum DDPlaybackPauseReason: Equatable {
    case inactive
    case background
    case cover
}






@MainActor enum DDRemoteOwner { static var instance: UUID? }

final class DDPlayback {
    static let shared = DDPlayback()
    private var stoppers: [UUID: () -> Void] = [:]
    private var starters: [UUID: () -> Void] = [:]
    private var sessionRetainers: [UUID: () -> Bool] = [:]


    private var coverLevels: [UUID: Int] = [:]
    private var lock = NSLock()

    private(set) var appIsActive = true
    private(set) var pauseReason: DDPlaybackPauseReason = .background

    private var coverCount = 0


    private var settingsCovers: Set<UUID> = []
    var coverHold: Bool { coverDepth > 0 }
    var coverDepth: Int { coverCount + settingsCovers.count }

    func isUncovered(level: Int) -> Bool { coverDepth == 0 || (level > 0 && coverDepth <= level) }

    func beginSettingsCover(_ owner: UUID) {
        guard settingsCovers.insert(owner).inserted else { return }
        pauseAll(reason: .cover, countLegacyCover: false)
    }

    func endSettingsCover(_ owner: UUID) {
        guard settingsCovers.remove(owner) != nil else { return }
        resumeAfterLastCover()
    }
    @MainActor private var offlineLibraryPresentations: Set<UUID> = []
    @MainActor var offlineLibraryPresented: Bool { !offlineLibraryPresentations.isEmpty }

    @MainActor func beginOfflineLibrary(_ presentation: UUID) {
        let wasPresented = offlineLibraryPresented
        offlineLibraryPresentations.insert(presentation)
        guard !wasPresented else { return }



        lock.lock()
        let stops = Array(stoppers.values)
        lock.unlock()
        let previous = pauseReason
        pauseReason = .cover
        stops.forEach { $0() }
        DDAudioEngineHub.shared.pauseAll()
        pauseReason = previous
    }

    @MainActor func endOfflineLibrary(_ presentation: UUID) {
        guard offlineLibraryPresentations.remove(presentation) != nil, !offlineLibraryPresented,
              appIsActive, !coverHold, UIApplication.shared.applicationState == .active else { return }
        startRegisteredPlayers()
    }



    static var bgPlay: Bool { UserDefaults.standard.bool(forKey: "douyin_bg_play_v1") }

    func register(_ id: UUID, stop: @escaping () -> Void, start: @escaping () -> Void,
                  retainsAudioSession: (() -> Bool)? = nil, playsInsideCover: Bool = false, coverLevel: Int = 0) {
        lock.lock(); defer { lock.unlock() }
        stoppers[id] = stop; starters[id] = start
        coverLevels[id] = coverLevel
        if let retainsAudioSession { sessionRetainers[id] = retainsAudioSession }
        else { sessionRetainers[id] = nil }

        let onTop = coverLevel > 0 && coverDepth > 0 && coverDepth <= coverLevel
            && UIApplication.shared.applicationState == .active
        let shouldStop = !appIsActive && !playsInsideCover && !onTop
        #if DEBUG
        ddWrite("DDBG register \(id.uuidString.prefix(4)) total=\(stoppers.count) appActive=\(appIsActive)")
        #endif
        if shouldStop { stop() }
    }
    func unregister(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        stoppers[id] = nil; starters[id] = nil; sessionRetainers[id] = nil; coverLevels[id] = nil
        #if DEBUG
        ddWrite("DDBG unregister \(id.uuidString.prefix(4)) total=\(stoppers.count)")
        #endif
    }

    func pauseForInactivity() {
        guard appIsActive else { return }
        lock.lock()
        let stops = Array(stoppers.values)
        lock.unlock()
        let previous = pauseReason
        pauseReason = .inactive
        appIsActive = false
        stops.forEach { $0() }
        if pauseReason == .inactive { pauseReason = previous }
    }
    func pauseAll(reason: DDPlaybackPauseReason = .background) {
        pauseAll(reason: reason, countLegacyCover: true)
    }

    private func pauseAll(reason: DDPlaybackPauseReason, countLegacyCover: Bool) {
        let addsLegacyCover = reason == .cover && countLegacyCover
        if addsLegacyCover { coverCount += 1 }
        let backgroundWhileCover = reason == .background && !appIsActive && coverHold
        if !backgroundWhileCover {
            guard DYLivePlaybackGate.apply(appIsActive: appIsActive, command: .pause) else {
                if addsLegacyCover { coverCount = max(0, coverCount - 1) }
                return
            }
            appIsActive = false
        }
        pauseReason = reason
        lock.lock()
        let stops = Array(stoppers.values)
        let retainers = Array(sessionRetainers.values)
        lock.unlock()
        #if DEBUG
        let label = reason == .background ? "background" : (reason == .cover ? "cover" : "inactive")
        ddWrite("DDBG pauseAll count=\(stops.count) reason=\(label)")
        #endif
        stops.forEach { $0() }
        if !Self.bgPlay {
            if Thread.isMainThread {
                MainActor.assumeIsolated { DDAudioEngineHub.shared.pauseAll() }
            } else {
                DispatchQueue.main.sync { MainActor.assumeIsolated { DDAudioEngineHub.shared.pauseAll() } }
            }
        }
        let keepSession = Self.bgPlay || retainers.contains { $0() }
        if !keepSession {
            if Thread.isMainThread { MainActor.assumeIsolated { DDAudioKeepAlive.release() } }
            else { DispatchQueue.main.sync { MainActor.assumeIsolated { DDAudioKeepAlive.release() } } }
            DDAudioSessionGuard.allowDeactivate {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }
    func resumeAll() {
        guard DYLivePlaybackGate.apply(appIsActive: appIsActive, command: .resume) else { return }
        appIsActive = true
        guard !coverHold else { startPlayersOnTop(); return }
        startRegisteredPlayers()
    }

    func releaseCover() {
        guard coverCount > 0 else { return }
        coverCount -= 1
        resumeAfterLastCover()
    }
    private func resumeAfterLastCover() {
        guard UIApplication.shared.applicationState == .active else { return }
        guard !coverHold else { startPlayersOnTop(); return }
        appIsActive = true
        startRegisteredPlayers()
    }

    private func startPlayersOnTop() {
        lock.lock()
        let s = starters.filter { id, _ in let l = coverLevels[id] ?? 0; return l > 0 && coverDepth <= l }.map(\.value)
        lock.unlock()
        guard !s.isEmpty else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: DYLaunchMute.sessionOptions)
        try? AVAudioSession.sharedInstance().setActive(true)
        s.forEach { $0() }
    }
    private func startRegisteredPlayers() {
        lock.lock(); let s = Array(starters.values); lock.unlock()
        #if DEBUG
        ddWrite("DDBG resumeAll count=\(s.count)")
        #endif
        if !s.isEmpty {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: DYLaunchMute.sessionOptions)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        s.forEach { $0() }
    }
}


enum DYMedia {
    static let headers = [
        "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
        "Referer": "https://www.douyin.com/",
    ]
    static func asset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }

    static var liveHeaders: [String: String] {
        var h = headers
        h["Referer"] = "https://live.douyin.com/"
        return h
    }

    static func liveAsset(_ url: URL) -> AVURLAsset {
        var h = headers
        h["Referer"] = "https://live.douyin.com/"
        return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": h])
    }
}

extension PlayerPage {
    static func external(id: String, title: String, url: URL, durationSec: Double, isActive: Bool,
                         topInset: CGFloat, bottomInset: CGFloat, resumePosition: Double?,
                         compactChrome: Bool,
                         preparedPlayer: ((Bool) -> AVPlayer?)? = nil,
                         returnPlayer: ((AVPlayer) -> Bool)? = nil,
                         onEnded: (() -> Void)?, onDoubleTap: (() -> Void)?,
                         onSavePosition: @escaping (Double) -> Void, onClose: @escaping () -> Void,
                         fillWidth: Bool = true, onFillWidthChange: ((Bool) -> Void)? = nil,
                         danmaku: [DYDanmaku] = [], altURL: URL? = nil,
                         quality: String? = nil, fastURL: URL? = nil, posterURL: URL? = nil,
                         videoAspect: Double = 0,
                         headEndSeconds: Double? = nil, continuationURL: URL? = nil,
                         onSwipeLeft: (() -> Void)? = nil, onSwipeRight: (() -> Void)? = nil,
                         onContextMenu: (() -> Void)? = nil, boost: DYBoostControl? = nil,
                         onHorizontalDrag: ((CGFloat, CGFloat) -> Void)? = nil,
                         onHorizontalDragEnd: ((CGFloat, CGFloat, CGFloat, Bool) -> Void)? = nil) -> PlayerPage {
        PlayerPage(id: id, url: url, knownDuration: durationSec, isActive: isActive, bottomInset: bottomInset,
                   resumePosition: resumePosition, preparedPlayer: preparedPlayer, returnPlayer: returnPlayer, onEnded: onEnded,
                   onDoubleTap: onDoubleTap, onSavePosition: onSavePosition, fillWidth: fillWidth,
                   onFillWidthChange: onFillWidthChange,
                   topInset: topInset, danmaku: danmaku, altURL: altURL, quality: quality, fastURL: fastURL,
                   posterURL: posterURL, headEndSeconds: headEndSeconds,
                   continuationURL: continuationURL, videoAspect: videoAspect, title: title,
                   navigationSwipes: onSwipeLeft != nil || onSwipeRight != nil || onContextMenu != nil || onHorizontalDrag != nil,
                   onSwipeLeft: onSwipeLeft, onSwipeRight: onSwipeRight,
                   onContextMenu: onContextMenu, boost: boost,
                   onHorizontalDrag: onHorizontalDrag, onHorizontalDragEnd: onHorizontalDragEnd)
    }
}


final class PageLife {
    var alive = false
    var generation = 0
}



@MainActor final class DDPeekInfo: ObservableObject {
    static let shared = DDPeekInfo()
    @Published var on = false


    static let lingerSeconds: Double = 3
    private var hideTask: Task<Void, Never>?

    func show() {
        hideTask?.cancel(); hideTask = nil
        on = true
    }

    func hide(after delay: Double = DDPeekInfo.lingerSeconds) {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.15)) { self.on = false }
        }
    }

    func hideNow() {
        hideTask?.cancel(); hideTask = nil
        on = false
    }
}



@MainActor final class DDRailProgress: ObservableObject {
    static let shared = DDRailProgress()
    @Published var fraction: Double = 0
    @Published var seeking = false
    var ownerID = ""
    func update(id: String, fraction: Double, seeking: Bool) {
        ownerID = id
        let f = fraction.isFinite ? max(0, min(1, fraction)) : 0

        if abs(f - self.fraction) > 0.005 || f == 0 || f == 1 { self.fraction = f }
        if self.seeking != seeking { self.seeking = seeking }
    }
}



@MainActor final class DYBoostControl: ObservableObject {

    @Published var boosting = false {
        didSet { if DYBoostRouter.shared.control === self { DYBoostRouter.shared.boosting = boosting } }
    }
    var press: (Bool) -> Void = { _ in }
    private var held = false
    private var lastEnd = Date.distantPast

    var blocksTap: Bool { held || Date().timeIntervalSince(lastEnd) < 0.8 }
    func begin() {
        guard !held else { return }
        held = true
        #if DEBUG
        DYGestureDiagnostics.shared.boostStarts += 1
        #endif
        press(true)
    }
    func end() { guard held else { return }; held = false; lastEnd = Date(); press(false) }
}


enum DYBoostTiming {
    static let holdSeconds: Double = 0.3
}



@MainActor final class DYBoostRouter: ObservableObject {
    static let shared = DYBoostRouter()
    weak var control: DYBoostControl?
    @Published var boosting = false
    func adopt(_ c: DYBoostControl) {
        control = c
        if boosting != c.boosting { boosting = c.boosting }
    }
    func begin() { control?.begin() }
    func end() { control?.end() }
}


struct DDBoostFade<Content: View>: View {
    @ObservedObject private var router = DYBoostRouter.shared
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .opacity(router.boosting ? 0 : 1)
            .animation(.easeOut(duration: 0.15), value: router.boosting)
    }
}


struct DYHoldBoost: ViewModifier {
    let control: DYBoostControl
    @GestureState private var holding = false
    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                LongPressGesture(minimumDuration: DYBoostTiming.holdSeconds)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .updating($holding) { value, state, _ in
                        if case .second(true, _) = value { state = true }
                    })
            .onChange(of: holding) { _, now in now ? control.begin() : control.end() }
    }
}




struct DYHoldBoostArea: ViewModifier {
    let control: DYBoostControl?
    func body(content: Content) -> some View {
        if let control {
            content
                .contentShape(Rectangle())
                .modifier(DYHoldBoost(control: control))
        } else {
            content
        }
    }
}

struct PlayerPage: View {
    @Environment(\.dyRestrictsPlaybackToPane) private var restrictsPlaybackToPane

    @Environment(\.dyTouchpadEngaged) private var touchpadEngaged

    private var playbackSafeAreaEdges: Edge.Set {
        restrictsPlaybackToPane ? [] : .all
    }
    @Environment(\.dyOfflineVideoPlayback) private var offlineVideoContext
    @Environment(\.duoCleanScreen) private var cleanScreen
    @Environment(\.duoContentInsets) private var chromeInsets
    @Environment(\.ddCoverLevel) private var coverLevel
    let id: String
    let url: URL
    let knownDuration: Double
    let isActive: Bool
    let bottomInset: CGFloat
    let resumePosition: Double?
    let preparedPlayer: ((Bool) -> AVPlayer?)?

    var returnPlayer: ((AVPlayer) -> Bool)? = nil
    let onEnded: (() -> Void)?
    let onDoubleTap: (() -> Void)?
    let onSavePosition: (Double) -> Void

    var fillWidth: Bool = true
    var onFillWidthChange: ((Bool) -> Void)? = nil
    var topInset: CGFloat = 0

    var danmaku: [DYDanmaku] = []

    var altURL: URL? = nil

    var quality: String? = nil

    var fastURL: URL? = nil

    var posterURL: URL? = nil


    var headEndSeconds: Double? = nil

    var continuationURL: URL? = nil
    @State private var continued = false
    @State private var firstFrame = false
    @State private var offlineBadgeVisible = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var videoAspect: Double = 0

    var title: String = ""
    var navigationSwipes = false
    var onSwipeLeft: (() -> Void)? = nil
    var onSwipeRight: (() -> Void)? = nil
    var onContextMenu: (() -> Void)? = nil
    var boost: DYBoostControl? = nil
    var onHorizontalDrag: ((CGFloat, CGFloat) -> Void)? = nil
    var onHorizontalDragEnd: ((CGFloat, CGFloat, CGFloat, Bool) -> Void)? = nil

    @AppStorage("douyin_chrome_mode_v1") private var chromeModeRaw = "classic"
    private var progressOnRail: Bool {
        offlineContext?.inLibrary != true && (chromeModeRaw == "minimal" || chromeModeRaw == "rail")
    }

    @State private var playbackReports = DYPlaybackReportState()

    @AppStorage("douyin_muted_v1") private var muted = false


    private var outMuted: Bool { muted || !DDAudioFloor.may(id) }
    @Environment(\.ddScale) private var ui

    private var dmStress: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["RETIK_DM_STRESS"] == "1"
        #else
        false
        #endif
    }

    @State private var player: AVPlayer?
    @AppStorage(DYAutoPiP.storageKey) private var autoPiP = false
    @StateObject private var pictureInPicture = DYPictureInPicture()
    @State private var imgGen: AVAssetImageGenerator?
    @State private var duration: Double = 0


    @State private var clock = DDPlaybackClock()
    private var current: Double {
        get { clock.current }
        nonmutating set {
            guard clock.current != newValue else { return }
            clock.current = newValue
        }
    }
    @State private var pendingOfflineSeek: Double?
    @State private var isPlaying = false

    @State private var userPaused = false
    @State private var seeking = false
    @State private var seekPreview: Double = 0
    @State private var seekDelta: Double = 0
    @State private var previewImage: UIImage?
    @State private var lastPreviewAt: Double = 0

    @State private var seekGen = 0
    @State private var holdAnchor: Double = 0
    @State private var rateBoost = false

    @AppStorage("douyin_playback_rate_v1") private var playbackRate = 1.0

    @State private var lockedBoost = false





    private var liveRate: Double {
        let v = UserDefaults.standard.double(forKey: "douyin_playback_rate_v1")
        return v > 0 ? v : 1.0
    }
    private var effectiveRate: Double { lockedBoost ? 2 : liveRate }
    private func rateText(_ r: Double) -> String {
        r == r.rounded() ? String(format: "%.0f×", r) : String(format: "%g×", r)
    }
    @State private var dmClockStore = DYDanmakuClockStore()
    @State private var timeToken: Any?
    @State private var observedPlayer: AVPlayer?
    @State private var observedItem: AVPlayerItem?
    @State private var currentItemObserver: NSKeyValueObservation?
    @State private var itemStatusObserver: NSKeyValueObservation?
    @State private var stallGuard: NSKeyValueObservation?

    @State private var stallReasonGuard: NSKeyValueObservation?
    @State private var unstallCount = 0
    @State private var endObserver: NSObjectProtocol?
    @State private var barWidth: CGFloat = 1
    @State private var vlc: VLCPlayerController?
    @State private var vlcURL: URL?
    @State private var playbackIsActive = false
    @State private var vlcDeadline: Task<Void, Never>?
    @State private var savedPlaybackStarted = false
    @State private var savedPlaybackCompleted = false
    @State private var avRetried = false

    @State private var ffWatch = DDFirstFrameWatch()
    @State private var ffFellBack = false

    @State private var layerReady = false

    @State private var hdPlayer: AVPlayer?
    @State private var hdVisible = false

    @State private var nextPlayer: AVPlayer?
    @State private var nextPrimedAt: Double = 0
    @State private var nextOpacity: Double = 0
    @State private var stalledTicks = 0
    @State private var headCompleted = false
    private var hadStagedHead: Bool { headEndSeconds != nil && continuationURL != nil }
    @State private var telemetry = DYPlaybackTelemetry()
    @State private var fastT0 = Date()
    @State private var seamAudio = DDSeamlessController()
    @State private var playbackID = UUID()

    @State private var pageLife = PageLife()
    @AppStorage(DYVideoAmbient.key) private var ambientLevel = DYVideoAmbient.defaultLevel
    @State private var videoScale: CGFloat = 1
    @Environment(\.dyUsesClassicVideoLayout) private var usesClassicVideoLayout
    @Environment(\.dyCommentVideoFrame) private var commentVideoFrame
    @Environment(\.accessibilityReduceMotion) private var commentReduceMotion


    private var showsVideoAboveComments: Bool { isActive && commentVideoFrame != nil }

    private var fillsVideoPlane: Bool { fillWidth && !showsVideoAboveComments }

    private var actualRate: Double { rateBoost ? 2 : effectiveRate }
    private var playRate: Float { Float(actualRate) }

    private var offlineContext: DYOfflinePlaybackContext? {
        offlineVideoContext?.id == id ? offlineVideoContext : nil
    }
    private var canControlPlayback: Bool {
        playbackIsActive && (!DDPlayback.shared.offlineLibraryPresented || offlineContext?.inLibrary == true)
    }

    @State private var handoffPosition: Double?
    private var initialResumePosition: Double? {
        guard let seconds = handoffPosition ?? resumePosition, seconds.isFinite,
              seconds > (offlineContext?.inLibrary == true ? 0 : 1) else { return nil }
        return seconds
    }

    private func savePosition(_ seconds: Double) {


        onSavePosition(pendingOfflineSeek ?? seconds)
    }

    private func recordOfflinePosition(_ seconds: Double) {
        guard firstFrame, playbackIsActive, !seeking, pendingOfflineSeek == nil else { return }
        offlineContext?.onPositionUpdate?(seconds)
    }

    private func restorePosition(_ seconds: Double, using player: AVPlayer) {
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        guard offlineContext?.inLibrary == true else {

            if handoffPosition != nil { player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) }
            else { player.seek(to: time) }
            return
        }
        pendingOfflineSeek = seconds
        current = seconds
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak player] done in
            DispatchQueue.main.async {
                guard done, let player, self.player === player, pendingOfflineSeek == seconds else { return }
                pendingOfflineSeek = nil
            }
        }
    }

    private var playingLocalFile: Bool {
        let source = vlcURL ?? (player?.currentItem?.asset as? AVURLAsset)?.url
        guard let source, source.isFileURL, let offlineContext else { return false }
        if !offlineContext.inLibrary, source == DYVideoCache.fileURL(id) { return true }
        return source == offlineContext.localURL()
    }

    var body: some View {
        let offlinePosition = isActive && firstFrame && playingLocalFile ? offlineContext?.position : nil
        ZStack {

            Color.black



            if ambientLevel > 0, vlc == nil, let player {
                DYAmbientBackdrop(player: player, active: isActive, dim: DYVideoAmbient.dim, fillWidth: fillWidth)

                    .ignoresSafeArea(edges: restrictsPlaybackToPane ? .vertical : .all)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("douyin.video.ambient")
            }
            if usesClassicVideoLayout {
                GeometryReader { geometry in
                    let fitted = DYVideoFit.contentSize(container: geometry.size, videoAspect: videoAspect,
                                                       fillWidth: fillsVideoPlane)
                    let placement = showsVideoAboveComments
                        ? DYVideoFit.commentPlacement(viewport: geometry.frame(in: .global), fitted: fitted, target: commentVideoFrame)
                        : (scale: CGFloat(1), offset: CGSize.zero)
                    ZStack {
                        videoPlane
                            .mask {
                                Rectangle()
                                    .frame(width: fitted.width, height: fitted.height)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                            .scaleEffect(showsVideoAboveComments ? 1 : videoScale)
                            .modifier(DYClosedPortraitAlignment(viewport: geometry.size,
                                                               videoAspect: videoAspect, fills: fillsVideoPlane))
                        if !cleanScreen && isActive && !isPlaying && (player != nil || vlc != nil) && !seeking {
                            Image(systemName: "play.fill").font(.system(size: 52 * ui)).foregroundStyle(.white.opacity(0.75))
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .scaleEffect(placement.scale)
                    .offset(x: placement.offset.width, y: placement.offset.height)
                    .animation(commentReduceMotion ? nil : .snappy, value: showsVideoAboveComments)
                    .allowsHitTesting(false)
                }
            } else {
                GeometryReader { outer in


                    let lift = showsVideoAboveComments
                        ? DYVideoFit.commentPlacement(viewport: outer.frame(in: .global),
                                                      fitted: DYVideoFit.contentSize(container: outer.size, videoAspect: videoAspect, fillWidth: false),
                                                      target: commentVideoFrame)
                        : (scale: CGFloat(1), offset: CGSize.zero)
                    videoPlane
                    .mask {
                    GeometryReader { geometry in
                        let fitted = DYVideoFit.contentSize(container: geometry.size, videoAspect: videoAspect, fillWidth: fillsVideoPlane)
                        Rectangle()
                            .frame(width: fitted.width, height: fitted.height)
                            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                    }
                    }
                    .scaleEffect(showsVideoAboveComments ? 1 : videoScale)
                    .allowsHitTesting(false)

                        .modifier(DYClosedPortraitAlignment(viewport: outer.size,
                                                           videoAspect: videoAspect, fills: fillsVideoPlane))
                    .scaleEffect(lift.scale)
                    .offset(x: lift.offset.width, y: lift.offset.height)
                    .animation(commentReduceMotion ? nil : .snappy, value: showsVideoAboveComments)
                }
            }
            if !cleanScreen && isActive && !touchpadEngaged && (!danmaku.isEmpty || dmStress) {
                DYDanmakuLayer(items: danmaku, clockStore: dmClockStore, topInset: topInset)
            }

            if player != nil || vlc != nil { gestures }
            #if DEBUG
            Text(String(format: "%.2f", videoScale)).font(.caption2).opacity(0.01)
                .accessibilityIdentifier("douyin.video.zoom")
                .allowsHitTesting(false)
            Text(fillWidth ? "fill" : "fit").font(.caption2).opacity(0.01)
                .accessibilityIdentifier("douyin.video.fitMode")
                .allowsHitTesting(false)
            Text("\(DYGestureDiagnostics.shared.boostStarts)").font(.caption2).opacity(0.01)
                .accessibilityIdentifier("douyin.video.boostStarts")
                .allowsHitTesting(false)
            if isActive {

                Text((showsVideoAboveComments ? "lifted" : "inPlace") + String(format: " a=%.2f", videoAspect)).font(.caption2).opacity(0.01)
                    .accessibilityIdentifier("douyin.video.lift").allowsHitTesting(false)
                Text(isPlaying ? "playing" : "paused").font(.caption2).opacity(0.01)
                    .accessibilityIdentifier("douyin.video.playback").allowsHitTesting(false)
                Text(!pictureInPicture.supported ? "unsupported" : pictureInPicture.active ? "active" : (pictureInPicture.canStart ? "ready" : "waiting"))
                    .font(.caption2).opacity(0.01)
                    .accessibilityIdentifier("douyin.video.pipState").allowsHitTesting(false)
            }
            #endif
            if seeking && !cleanScreen {
                seekHUD
            }
            if !usesClassicVideoLayout && !cleanScreen && isActive && !isPlaying && (player != nil || vlc != nil) && !seeking {
                Image(systemName: "play.fill").font(.system(size: 52 * ui)).foregroundStyle(.white.opacity(0.9))
                    .themeShadow(.mediaLabel)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            playbackBadge(offlinePosition: offlinePosition)

                .padding(.leading, 14)
                .padding(.top, DYDuoMetrics.isDuoHardware ? 66 * ui : DYDuoMetrics.windowSafeTop + 56)
                .animation(commentReduceMotion ? nil : .easeOut(duration: 0.18), value: offlineBadgeVisible)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            if isActive && !cleanScreen && !progressOnRail {
                DDClockReader(clock: clock) { cur in
                progressBar(cur)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("视频进度")
                    .accessibilityValue("\(Int(cur.isFinite ? cur : 0)) / \(Int(duration.isFinite ? duration : 0)) 秒")
                    .accessibilityIdentifier("douyin.progress")
                    .padding(chromeInsets)
                    .padding(.bottom, DYDuoMetrics.mediaBottomPadding(bottomInset))
                }
            }
        }
        .clipped()
        .task(id: offlinePosition) {
            offlineBadgeVisible = offlinePosition != nil
            guard offlineBadgeVisible else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            offlineBadgeVisible = false
        }
        .sensoryFeedback(.impact(weight: .light), trigger: rateBoost) { old, new in !old && new }
        .onAppear {
            let life = pageLife
            life.alive = true
            life.generation += 1
            let generation = life.generation
            playbackIsActive = isActive

            if isActive, player == nil, vlc == nil, offlineContext?.inLibrary != true {
                handoffPosition = DDNowPlaying.handoff(id, to: playbackID)
                DYLiveModel.log("DDB13 setup \(id.suffix(6)) handoff=\(handoffPosition.map { String(format: "%.2f", $0) } ?? "nil") resume=\(resumePosition.map { String(format: "%.2f", $0) } ?? "nil") now=\(DDNowPlaying.id.suffix(6))@\(String(format: "%.2f", DDNowPlaying.time))")
            }
            if player == nil, vlc == nil {

                if isActive { DYSwipeProbe.mark("setup-active(\(id.suffix(4)))"); setup() }
                else if let pre = preparedPlayer?(isActive) {


                    setup(prepared: pre)
                } else if preparedPlayer == nil {
                    // Pooled feeds own the warm budget. A missing prepared player
                    // must not create an extra remote decoder for an off-screen page.
                    DispatchQueue.main.asyncAfter(deadline: .now() + DYPlaybackTelemetry.setupDelay) { [self] in



                        guard life.alive, life.generation == generation else { return }
                        if player == nil, vlc == nil { DYSwipeProbe.mark("setup-deferred(\(id.suffix(4)))"); setup() }
                    }
                }
            }
            #if DEBUG
            DYSearchPlaybackProbe.register(playbackID, id: id) {
                let time = player?.currentTime().seconds ?? vlc?.current ?? 0
                let hub = DDAudioEngineHub.shared
                return ["id": id, "instance": playbackID.uuidString,
                        "rate": player?.rate ?? (vlc?.isPlaying == true ? 1 : 0),
                        "time": time.isFinite ? time : 0,
                        "ready": firstFrame, "library": offlineContext?.inLibrary == true,
                        "active": playbackIsActive, "playing": isPlaying,
                        "remote": DDRemoteOwner.instance == playbackID,
                        "engine": hub.activeOwner == seamAudio.ownerID && hub.playerNode.isPlaying]
            }
            #endif
            boost?.press = { handleLongPress($0) }
            if isActive { bindRemote() }

            let playsInsideCover = offlineContext?.inLibrary == true && UIApplication.shared.applicationState == .active
            DDPlayback.shared.register(playbackID, stop: { pauseForBackground() }, start: { resumeAfterBackground() },
                                       retainsAudioSession: { !DDPlayback.shared.coverHold && pictureInPicture.keepsPlaybackOnExit },
                                       playsInsideCover: playsInsideCover, coverLevel: coverLevel)
        }
        .onDisappear {
            releaseTouchpad()
            if playbackIsActive {
                noteNowPlaying(vlc?.current ?? seamAudio.currentMediaTime ?? player?.currentTime().seconds ?? current, force: true)
                reportPlaybackWaiting(false)
                DYLiveModel.log("DDB13 disappear \(id.suffix(6)) at=\(String(format: "%.2f", DDNowPlaying.time))")
            }
            DDNowPlaying.release(playbackID, whilePlaying: playbackIsActive)
            playbackIsActive = false
            if DDRemoteOwner.instance == playbackID { clearRemote() }
            #if DEBUG
            DYSearchPlaybackProbe.unregister(playbackID, id: id)
            #endif
            DDPlayback.shared.unregister(playbackID)
            telemetry.end()
            pageLife.alive = false
            teardown()
        }

        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            pauseForBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: DDAudioSessionGate.lostNotification)) { _ in
            resumeIfStolen()
        }

        .onReceive(NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification)) { note in
            guard let p = player, (note.object as AnyObject?) === p, p.rate == 0 else { return }
            let reason = note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
            guard reason == .audioSessionInterrupted || DDAudioSessionGate.recentlyLost else { return }
            resumeIfStolen(reason: reason?.rawValue ?? "-")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            DDAudioSessionGate.invalidate()
            pictureInPicture.didEnterBackground()
            pauseForBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in



            guard DDPlayback.shared.isUncovered(level: coverLevel) || offlineContext?.inLibrary == true else {
                DYLiveModel.log("DDRESUME skip id=\(id.suffix(6)) cover")
                return
            }
            resumeAfterBackground()
            retryInitialPlaybackAfterNetworkGrant()
        }
        .onReceive(DYOfflineDownloads.shared.$isOffline.removeDuplicates().dropFirst()) { offline in
            if !offline { retryInitialPlaybackAfterNetworkGrant() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification).receive(on: DispatchQueue.main)) { note in
            guard playbackIsActive, isPlaying,
                  let p = player, let failedItem = note.object as? AVPlayerItem,
                  failedItem === p.currentItem else { return }
            let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError).map { "\($0.domain)/\($0.code)" } ?? "-"
            DYLiveModel.log("DDPLAYFAIL \(id.suffix(6)) at=\(String(format: "%.1f", p.currentTime().seconds)) err=\(err) app=\(UIApplication.shared.applicationState.rawValue)")

            guard UIApplication.shared.applicationState == .active else { return }
            if offlineContext == nil { current = p.currentTime().seconds }
            retryPlayback()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.playbackStalledNotification).receive(on: DispatchQueue.main)) { note in
            guard offlineContext != nil, playbackIsActive, isPlaying,
                  let p = player, let stalledItem = note.object as? AVPlayerItem,
                  stalledItem === p.currentItem else { return }
            watchdog(p)
        }
        .onChange(of: offlineContext?.localOnly) { _, localOnly in
            guard localOnly == true, !playingLocalFile, player != nil || vlc != nil else { return }
            teardown()
            avRetried = false
            firstFrame = false
            setup()
        }
        .onChange(of: cleanScreen) { _, _ in
            guard let p = player, vlc == nil else { return }
            bindSeamlessAudio(to: p, initialPos: p.currentTime().seconds, active: isActive, playing: isPlaying)
        }
        .onChange(of: autoPiP) { _, _ in
            guard let p = player, vlc == nil else { return }
            bindSeamlessAudio(to: p, initialPos: p.currentTime().seconds, active: isActive, playing: isPlaying)
        }
        .onChange(of: rateBoost) { _, on in boost?.boosting = on }



        .onReceive(clock.$current) { _ in pushRailProgress(); syncTouchpad() }
        .onChange(of: touchpadEngaged) { _, _ in syncTouchpad() }
        .onChange(of: isPlaying) { _, _ in syncTouchpad() }
        .onChange(of: seeking) { _, _ in pushRailProgress() }
        .onChange(of: seekPreview) { _, _ in if seeking { pushRailProgress() } }
        .onChange(of: isActive) { _, active in if !active, rateBoost { handleLongPress(false) } }
        .onChange(of: muted) { _, m in
            guard isActive else { return }
            seamAudio.setMuted(m || !DDAudioFloor.may(id))
            vlc?.mediaPlayer.audio?.isMuted = m || !DDAudioFloor.may(id)
        }

        .onReceive(NotificationCenter.default.publisher(for: DDAudioFloor.changed)) { note in
            applyAudioFloor(phase: note.userInfo?["phase"] as? String, to: note.userInfo?["to"] as? String)
        }

        .onChange(of: playbackRate) { _, newRate in

            guard isActive else { return }
            if !rateBoost { lockedBoost = false }
            let target = rateBoost ? 2 : newRate


            if let v = vlc { v.setRate(Float(target)); dmClockStore.sync(v.current, playing: v.isPlaying, rate: target) }
            else if isPlaying {
                seamAudio.setRate(Float(target))
                dmClockStore.sync(seamAudio.currentMediaTime ?? player?.currentTime().seconds ?? current, playing: isPlaying, rate: target)
            }
        }

        .onChange(of: lockedBoost) { _, _ in
            if vlc == nil, isPlaying, !rateBoost { seamAudio.setRate(Float(effectiveRate)) }
        }
        .onChange(of: isActive) { _, active in
            if !active, playbackIsActive {
                noteNowPlaying(vlc?.current ?? seamAudio.currentMediaTime ?? player?.currentTime().seconds ?? current, force: true)
                reportPlaybackWaiting(false)
            }
            playbackIsActive = active
            if active { player?.currentItem?.preferredForwardBufferDuration = DYPlaybackWarmPolicy.currentPlaybackForwardBufferSeconds }
            if active { syncTouchpad() } else { releaseTouchpad() }
            if !active { DDNowPlaying.release(playbackID, whilePlaying: false); handoffPosition = nil }
            if !active { playbackReports.lastNowPlayingNote = nil; playbackReports.lastReportedWaiting = nil }
            if active { DYStreamStore.shared.activate(id, at: initialResumePosition ?? 0) }
            if !active {
                if DDRemoteOwner.instance == playbackID { clearRemote() }
                savedPlaybackStarted = false
                vlcDeadline?.cancel()
                vlcDeadline = nil
            }
            if !active { lockedBoost = false; videoScale = DYVideoFit.releasedScale }
            if active { bindRemote() }


            if active && (userPaused || !canControlPlayback) { return }
            if let v = vlc {
                if active {
                    v.mediaPlayer.audio?.isMuted = outMuted
                    v.resume()
                    isPlaying = true
                    watchVLC(v)
                } else { v.pause(); isPlaying = false; savePosition(v.current) }
                return
            }
            if !active && hdPlayer != nil { revertToHD() }
            guard let p = player else { if active { setup() }; return }
            if active, p.currentItem == nil || p.currentItem?.status == .failed {
                if offlineContext != nil { retryPlayback() } else { rebuild() }
                return
            }
            if active, shouldFastStart(p) {
                try? AVAudioSession.sharedInstance().setCategory(.playback, options: DYLaunchMute.sessionOptions)
                try? AVAudioSession.sharedInstance().setActive(true)
                startFast(hd: p)
                return
            }
            if active {
                DYSwipeProbe.active(id)

                DDAudioSessionGate.ensureActive()
                isPlaying = true

                if DYPlaybackTelemetry.bufferedAhead(p) >= 1.0, p.currentItem?.status == .readyToPlay,
                   seamAudio.mode == .fallbackAVPlayer || seamAudio.mode == .noAudio {
                    p.isMuted = seamAudio.mode == .noAudio || outMuted
                    p.playImmediately(atRate: playRate)
                }
                seamAudio.setActive(true, isPlaying: true, rate: playRate, muted: outMuted)
                DYSwipeProbe.rate()
                noteAudioGrant()
                let shown = firstFrame
                telemetry.begin(p, id: id, duration: knownDuration)
                kickIfOverCautious(p)
                DYLiveModel.log("DDFRAME \(id) shown=\(shown) t=\(String(format: "%.2f", p.currentTime().seconds)) audio=\(seamAudio.mode)")
                #if DEBUG
                logSwipeStart(p)
                #endif
                watchdog(p)
                watchFirstFrame(p)
            } else {
                ffWatch.stop()
                telemetry.end()
                let savedPos = seamAudio.currentMediaTime ?? p.currentTime().seconds
                isPlaying = false
                seamAudio.setActive(false, isPlaying: false, rate: 1, muted: true)
                savePosition(savedPos)
            }
        }
    }

    private var videoPlane: some View {
        ZStack {
            if let vlc {

                VLCPlayerSurface(controller: vlc, fillWidth: fillsVideoPlane).ignoresSafeArea(edges: playbackSafeAreaEdges)
            } else if let player {


                ZStack {
                    VideoSurface(player: player, fillWidth: fillsVideoPlane, onReady: { if !firstFrame { firstFrame = true }; layerReady = true; DYReadiness.mark(id) },
                                 pictureInPicture: pictureInPicture,
                                 pictureInPictureEnabled: DYAutoPiP.shortVideoWantsAutomaticPiP(
                                     preference: autoPiP, cleanScreen: cleanScreen, isActive: isActive),
                                 onPictureInPictureClose: {
                                     userPaused = true
                                     pauseInlineForBackground()
                                 },
                                 onPictureInPictureUnavailable: {
                                     if !DDPlayback.bgPlay { pauseInlineForBackground() }
                                 })
                        .ignoresSafeArea(edges: playbackSafeAreaEdges)


                    if let np = nextPlayer {
                        VideoSurface(player: np, fillWidth: fillsVideoPlane)
                            .ignoresSafeArea(edges: playbackSafeAreaEdges)
                            .opacity(nextOpacity)
                            .allowsHitTesting(false)
                    }
                }
            } else {
                ProgressView().tint(.white)
            }
            if vlc == nil, let hd = hdPlayer {

                VideoSurface(player: hd, fillWidth: fillsVideoPlane).ignoresSafeArea(edges: playbackSafeAreaEdges)
                    .opacity(hdVisible ? 1 : 0.001).allowsHitTesting(false)
            }

        }
    }

    private func pushRailProgress() {
        guard isActive, progressOnRail else { return }
        let pos = seeking ? seekPreview : current
        DDRailProgress.shared.update(id: id, fraction: duration > 0 ? pos / duration : 0, seeking: seeking)
    }


    private func handleLongPress(_ pressing: Bool) {

        if let v = vlc {
            if pressing { v.setRate(2); rateBoost = true } else if rateBoost { v.setRate(Float(effectiveRate)); rateBoost = false }
            return
        }
        guard let p = player else { return }
        DYBoostProbe.begin(pressing ? "on" : "off", mode: "\(seamAudio.mode)", player: p)

        if pressing { rateBoost = true; seamAudio.setRate(2) }
        else if rateBoost {
            rateBoost = false
            if isPlaying { seamAudio.setRate(Float(effectiveRate)) } else { seamAudio.pause() }
        }
    }



    private func unlockBoost() {
        lockedBoost = false; rateBoost = false
        if let v = vlc { v.setRate(Float(liveRate)) }
        else if isPlaying { seamAudio.setRate(Float(liveRate)) } else { seamAudio.pause() }
    }

    private func beginSeekGesture() {
        guard duration > 0 else { return }
        if let v = vlc { current = v.current }
        else if let aSec = seamAudio.currentMediaTime { current = aSec }
        else if let p = player { current = p.currentTime().seconds } else { return }
        holdAnchor = current
        seekPreview = current
        seeking = true
    }

    private func changeSeekGesture(_ dx: CGFloat, _ w: CGFloat) {
        guard duration > 0, seeking else { return }
        seekPreview = max(0, min(duration, holdAnchor + dx / max(w, 1) * duration * 0.9))
        seekDelta = seekPreview - current
        requestPreview(seekPreview)
    }

    private func endSeekGesture() {
        if seeking { finishSeek() }
    }


    private func finishSeek() {
        imgGen?.cancelAllCGImageGeneration()
        let target = seekPreview
        let probe = DDSeekProbe.drain()
        seekTo(target); seeking = false; previewImage = nil
        guard let p = player, vlc == nil else { return }
        let t0 = Date(), gen = seekGen
        func check(_ n: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard player === p else { return }
                if gen != seekGen {
                    DYLiveModel.log("DDSEEKNET \(id.suffix(6)) to=\(String(format: "%.1f", target)) 未起播就又拖 \(String(format: "%.2f", Date().timeIntervalSince(t0)))s buf=\(String(format: "%.1f", DYPlaybackTelemetry.bufferedAhead(p)))s tcs=\(p.timeControlStatus.rawValue) why=\(p.reasonForWaitingToPlay?.rawValue ?? "-")")
                    return
                }
                let t = p.currentTime().seconds
                let moving = p.timeControlStatus == .playing && t > target - 1 && t < target + 5
                if moving || n >= 60 || !isPlaying {
                    DYLiveModel.log("DDSEEKNET \(id.suffix(6)) to=\(String(format: "%.1f", target)) ready=\(String(format: "%.2f", Date().timeIntervalSince(t0)))s\(moving ? "" : " 未起播 tcs=\(p.timeControlStatus.rawValue) why=\(p.reasonForWaitingToPlay?.rawValue ?? "-")") buf=\(String(format: "%.1f", DYPlaybackTelemetry.bufferedAhead(p)))s \(probe) | \(DYStreamStore.shared.debugLine(forVideo: id))")
                    return
                }
                check(n + 1)
            }
        }
        check(0)
    }


    private func syncTouchpad() {
        guard isActive else { return }
        let link = DYTouchpadLink.shared
        if link.player?.owner != playbackID {
            link.attach(.init(owner: playbackID,
                              seekBegan: { beginSeekGesture() },
                              seekChanged: { changeSeekGesture($0, $1) },
                              seekEnded: { endSeekGesture() },
                              boost: { handleLongPress($0) },
                              lockBoost: { lockedBoost = true },
                              unlockBoost: { unlockBoost() }))
        }
        if touchpadEngaged, !cleanScreen {
            DYTouchpadDanmaku.shared.publish(owner: playbackID, items: danmaku, clock: dmClockStore.snapshot)
        } else {
            DYTouchpadDanmaku.shared.clear(playbackID)
        }
    }

    private func releaseTouchpad() {
        DYTouchpadLink.shared.detach(playbackID)
        DYTouchpadDanmaku.shared.clear(playbackID)
    }



    private var gestures: some View {
        PlayerGestureView(
            onSingleTap: { togglePlay() },
            onDoubleTap: { _, _ in onDoubleTap?() },
            onLongPress: { pressing in handleLongPress(pressing) },

            onLongPressLock: { lockedBoost = true },

            onLongPressUnlock: { unlockBoost() },
            onContextMenu: onContextMenu,
            onSeekBegan: { beginSeekGesture() },
            onSeekChanged: { dx, w in changeSeekGesture(dx, w) },
            onSeekEnded: { endSeekGesture() },
            verticalFirst: true,
            onHorizontalSwipe: navigationSwipes && onHorizontalDrag == nil ? { left in
                if left { onSwipeLeft?() } else { onSwipeRight?() }
            } : nil,
            onHorizontalDrag: onHorizontalDrag,
            onHorizontalDragEnd: onHorizontalDragEnd,
            onPinchChanged: { scale in
                videoScale = min(1.2, max(0.8, scale))
            },
            onPinchEnded: { scale in

                DYVideoFit.applyPinchEnd(magnitude: scale, endedNormally: true, notify: onFillWidthChange)
                withAnimation(.snappy(duration: 0.22)) { videoScale = DYVideoFit.releasedScale }
            },
            onPinchCancelled: {
                withAnimation(.snappy(duration: 0.22)) { videoScale = DYVideoFit.releasedScale }
            }
        )
    }

    @ViewBuilder private func playbackBadge(offlinePosition: Int?) -> some View {
        if !cleanScreen {
            if !rateBoost, !seeking, offlineBadgeVisible || voiceOver,
               let position = offlinePosition, let offlineContext {
                DYOfflinePlaybackIndicator(position: position, total: offlineContext.total)
            } else if actualRate != 1 {
                playbackSpeedBadge
            }
        }
    }

    private var playbackSpeedBadge: some View {
        let detail: String?
        if rateBoost {
            detail = lockedBoost ? "上滑取消倍速" : "下滑锁定倍速"
        } else {
            detail = lockedBoost ? "已锁定本条 · 长按上滑取消" : nil
        }
        return DYPlaybackBadge(title: .speed(rateText(actualRate)), detail: detail,
                               showsLockInstructions: lockedBoost && !rateBoost)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("douyin.playbackSpeedHint")
    }

    private var seekHUD: some View {
        VStack(spacing: 10) {
            Group {
                if let img = previewImage {
                    Image(uiImage: img).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.black.opacity(0.4).overlay(ProgressView().tint(.white))
                }
            }
            .frame(width: 196 * ui, height: 110 * ui)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 8) {
                Text(fmt(seekPreview)).font(.subheadline.weight(.bold).monospacedDigit())
                Text("/ " + fmt(duration)).font(.caption.monospacedDigit()).opacity(0.6)
                Text((seekDelta >= 0 ? "+" : "") + String(format: "%.0fs", seekDelta))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(seekDelta >= 0 ? Color.green : Color.orange)
            }
            .foregroundStyle(.white)
        }
        .dyPlaybackHintStyle()
    }

    private func progressBar(_ cur: Double) -> some View {
        let pos = seeking ? seekPreview : cur
        let frac = duration > 0 ? max(0, min(1, pos / duration)) : 0

        return VStack(spacing: 0) {
            GeometryReader { g in
                ZStack(alignment: .leading) {

                    Capsule().fill(.white.opacity(seeking ? 0.28 : 0.12)).frame(height: (seeking ? 6 : 2) * ui)
                    Capsule().fill(.white.opacity(seeking ? 1 : 0.4)).frame(width: g.size.width * frac, height: (seeking ? 6 : 2) * ui)
                    Circle().fill(.white.opacity(seeking ? 1 : 0.45)).frame(width: (seeking ? 15 : 6) * ui, height: (seeking ? 15 : 6) * ui)
                        .offset(x: max(0, g.size.width * frac - (seeking ? 7.5 : 3) * ui))
                }
                .frame(maxHeight: .infinity)
                .onAppear { barWidth = g.size.width }
                .onChange(of: g.size.width) { _, w in barWidth = w }
            }
            .frame(height: 16 * ui)
            .padding(.horizontal, 16 * ui)

            .padding(.top, 20 * ui)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard duration > 0 else { return }
                        if !seeking { holdAnchor = current; seeking = true }
                        seekPreview = max(0, min(duration, holdAnchor + v.translation.width / max(barWidth, 1) * duration))
                        seekDelta = seekPreview - current
                        requestPreview(seekPreview)
                    }
                    .onEnded { _ in if seeking { finishSeek() } })
        }
    }




    private func makeItem(asset: AVAsset) -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        if let h = headEndSeconds, h > 0 {
            item.forwardPlaybackEndTime = CMTime(seconds: h, preferredTimescale: 600)
        }
        return item
    }


    @discardableResult
    private func continueFromRemote(_ p: AVPlayer) -> Bool {
        guard !continued, let remote = continuationURL else { return false }
        let start = headEndSeconds ?? p.currentTime().seconds

        if let np = nextPlayer, np.currentItem?.status == .readyToPlay {
            handOver(to: np, from: p, at: start, primed: true)
            return true
        }
        continued = true
        #if DEBUG
        ddWrite("DDHEAD continue remote(cold) at \(String(format: "%.1f", start))")
        #endif
        teardownPlayerOnly()
        let np = AVPlayer(playerItem: AVPlayerItem(asset: DYMedia.asset(remote)))
        np.automaticallyWaitsToMinimizeStalling = true
        player = np
        attachObservers(np)
        isPlaying = true
        bindSeamlessAudio(to: np, initialPos: start, active: isActive, playing: true)
        np.seek(to: CMTime(seconds: start, preferredTimescale: 600)) { _ in np.rate = playRate }
        watchdog(np)
        return true
    }


    private func primeContinuation() {
        guard !continued, nextPlayer == nil, let remote = continuationURL, let h = headEndSeconds, h > 0 else { return }


        let localFull = DYVideoCache.localURL(id)
        let src = localFull ?? remote
        let np = AVPlayer(playerItem: AVPlayerItem(asset: DYMedia.asset(src)))
        np.automaticallyWaitsToMinimizeStalling = true
        np.isMuted = true

        np.seek(to: CMTime(seconds: max(0, h - 0.4), preferredTimescale: 600),
                toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            DispatchQueue.main.async {
                np.play()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if self.nextPlayer === np { np.pause() } }
            }
        }
        nextOpacity = 0.01
        nextPlayer = np
        nextPrimedAt = h
        #if DEBUG
        ddWrite("DDHEAD prime at \(String(format: "%.1f", h)) src=\(localFull != nil ? "local" : "remote")")
        #endif
    }


    private func handOver(to np: AVPlayer, from old: AVPlayer, at start: Double, primed: Bool) {
        guard !continued else { return }
        continued = true
        #if DEBUG
        ddWrite("DDHEAD continue remote at \(String(format: "%.1f", start)) primed=\(primed)")
        #endif
        let wasPlaying = isPlaying
        np.isMuted = true


        np.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            DispatchQueue.main.async {
                if wasPlaying { np.rate = self.playRate }
                self.nextOpacity = 1

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    self.detachObservers(from: old)
                    self.player = np
                    self.nextOpacity = 0
                    self.nextPlayer = nil
                    self.attachObservers(np)
                    self.isPlaying = wasPlaying
                    self.bindSeamlessAudio(to: np, initialPos: np.currentTime().seconds, active: self.isActive, playing: wasPlaying)
                    self.watchdog(np)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { old.replaceCurrentItem(with: nil) }
                }
            }
        }
    }

    private func bindSeamlessAudio(to p: AVPlayer, initialPos: Double?, active: Bool, playing: Bool) {
        seamAudio.onBackgroundEnded = { [weak p] in
            guard let p, player === p, canControlPlayback, isPlaying else { return }
            noteSavedPlayback(completed: true)
            if completeOfflinePlayback() { return }
            if let onEnded { onEnded() }
            else {
                p.seek(to: .zero)
                seamAudio.loopToZero(rate: playRate, muted: outMuted)
            }
        }
        let nativeAudio = DYAutoPiP.bindsNativeAudio(preference: autoPiP, cleanScreen: cleanScreen)
        seamAudio.bind(player: p, initialPosition: initialPos, isActive: active, isPlaying: playing, rate: playRate, muted: outMuted,
                       useEngine: !nativeAudio && DDSeamlessController.engineWanted,
                       engineHandoff: !nativeAudio && DDSeamlessController.handoffWanted)
    }

    private func setup(prepared: AVPlayer? = nil) {
        resetPlayheadTracking(forceReport: false)
        let localURL = offlineContext?.localOnly == true ? offlineContext?.localURL() : nil
        if offlineContext?.localOnly == true, localURL == nil {
            if playbackIsActive { offlineContext?.onFailure() }
            return
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_FORCE_VLC"] == "1" {
            if knownDuration > 0 { duration = knownDuration }
            startVLC(); return
        }
        #endif
        if isActive { DYStreamStore.shared.activate(id, at: initialResumePosition ?? 0) }
        let candidate = prepared ?? preparedPlayer?(isActive)
        let pre = localURL == nil || (candidate?.currentItem?.asset as? AVURLAsset)?.url == localURL ? candidate : nil
        if isActive { pre?.currentItem?.preferredForwardBufferDuration = DYPlaybackWarmPolicy.currentPlaybackForwardBufferSeconds }
        DYLiveModel.log("DDSETUP \(id.suffix(6)) active=\(isActive) pre=\(pre != nil) status=\(pre?.currentItem?.status.rawValue ?? -1) buf=\(String(format: "%.1f", pre.map { DYPlaybackTelemetry.bufferedAhead($0) } ?? 0))s")
        #if DEBUG
        let preReady = pre?.currentItem?.status == .readyToPlay
        let preBuf = pre?.currentItem?.loadedTimeRanges.first.map { CMTimeGetSeconds($0.timeRangeValue.duration) } ?? 0
        #endif
        let asset = (pre?.currentItem?.asset as? AVURLAsset) ?? (localURL.map { AVURLAsset(url: $0) } ?? DYStream.asset(id: id, remote: url))
        let p = pre ?? AVPlayer(playerItem: makeItem(asset: asset))
        if localURL == nil, let pre, let h = headEndSeconds, pre.currentItem?.forwardPlaybackEndTime.seconds ?? 0 <= 0 {
            pre.currentItem?.forwardPlaybackEndTime = CMTime(seconds: h, preferredTimescale: 600)
        }
        p.automaticallyWaitsToMinimizeStalling = true
        player = p
        if knownDuration > 0 { duration = knownDuration }
        let gen = AVAssetImageGenerator(asset: DYStream.peekAsset(for: asset))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 180)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 1.5, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 1.5, preferredTimescale: 600)
        imgGen = gen
        attachObservers(p)
        ffWatch.attach(p.currentItem)
        if let seconds = initialResumePosition { restorePosition(seconds, using: p) }
        if isActive {
            let src = (p.currentItem?.asset as? AVURLAsset)?.url.scheme ?? "-"
            DYLiveModel.log("DDB13 restore \(id.suffix(6)) to=\(initialResumePosition.map { String(format: "%.2f", $0) } ?? "nil") src=\(src) status=\(p.currentItem?.status.rawValue ?? -1)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak p] in
                guard let p else { return }
                DYLiveModel.log("DDB13 after0.6s \(id.suffix(6)) t=\(String(format: "%.2f", p.currentTime().seconds)) rate=\(p.rate) seam=\(seamAudio.currentMediaTime.map { String(format: "%.2f", $0) } ?? "nil")")
            }
        }
        let shouldPlay = canControlPlayback && !userPaused
        if shouldPlay, shouldFastStart(p) {
            try? AVAudioSession.sharedInstance().setCategory(.playback, options: DYLaunchMute.sessionOptions)
            try? AVAudioSession.sharedInstance().setActive(true)
            startFast(hd: p)
            return
        }
        isPlaying = shouldPlay
        bindSeamlessAudio(to: p, initialPos: initialResumePosition, active: isActive, playing: shouldPlay)
        if shouldPlay {
            try? AVAudioSession.sharedInstance().setCategory(.playback, options: DYLaunchMute.sessionOptions)
            try? AVAudioSession.sharedInstance().setActive(true)
            p.rate = playRate
        }
        if shouldPlay {
            DYSwipeProbe.active(id)
            watchdog(p); telemetry.begin(p, id: id, duration: knownDuration)
            watchFirstFrame(p)
            noteAudioGrant()
        }
        else { primeFirstFrame(p) }
        #if DEBUG
        if isActive {
            let t0 = Date()
            func probe(_ n: Int) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    if p.currentTime().seconds > 0.05 {
                        ddWrite("DDSTART \(id) local=\(url.isFileURL) pre=\(pre != nil) preReady=\(preReady) preBuf=\(String(format: "%.1f", preBuf))s q=\(quality ?? "-") 起播用时=\(String(format: "%.2f", Date().timeIntervalSince(t0)))s 距启动=\(String(format: "%.2f", Date().timeIntervalSince(DDLaunch.t0)))s")
                    } else if n < 100 { probe(n + 1) }
                }
            }
            probe(0)

            if let list = ProcessInfo.processInfo.environment["RETIK_AUTOSEEK"] {
                let targets = list.split(separator: ",").compactMap { Double($0) }
                let gap = Double(ProcessInfo.processInfo.environment["RETIK_AUTOSEEK_GAP"] ?? "") ?? 12
                for (i, t) in targets.enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6 + Double(i) * gap) {
                        guard player === p, playbackIsActive else { return }
                        ddWrite("DDAUTOSEEK \(id.suffix(6)) #\(i) to=\(t)")
                        seeking = true; seekPreview = t; finishSeek()

                        for d in [1.0, 2, 4, 6, 9] {
                            DispatchQueue.main.asyncAfter(deadline: .now() + d) {
                                guard player === p else { return }
                                ddWrite("DDAUTOSEEKT \(id.suffix(6)) #\(i) +\(Int(d))s t=\(String(format: "%.1f", p.currentTime().seconds)) tcs=\(p.timeControlStatus.rawValue) buf=\(String(format: "%.1f", DYPlaybackTelemetry.bufferedAhead(p)))")
                            }
                        }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
            ddWrite("DDPLAY \(id) active=\(isActive) engine=\(vlc == nil ? "AV" : "VLC") status=\(p.currentItem?.status.rawValue ?? -1) t=\(p.currentTime().seconds) err=\(String(describing: p.currentItem?.error))")
        }
        #endif
    }

    #if DEBUG

    private func logSwipeStart(_ p: AVPlayer, fast: Bool = false) {
        let t0 = Date(), start = p.currentTime().seconds
        let it = p.currentItem
        let buf = it?.loadedTimeRanges.first.map { CMTimeGetSeconds($0.timeRangeValue.duration) } ?? 0
        let st = it?.status.rawValue ?? -1
        let local = (it?.asset as? AVURLAsset)?.url.isFileURL ?? false
        let dl = DYVideoCache.activeDownloads
        let th = ProcessInfo.processInfo.thermalState.rawValue
        func probe(_ n: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                guard player === p else { return }
                if p.currentTime().seconds > start + 0.05 {
                    ddWrite("DDSWIPE \(id) 起播=\(String(format: "%.2f", Date().timeIntervalSince(t0)))s fast=\(fast) local=\(local) status=\(st) buf=\(String(format: "%.1f", buf))s dl=\(dl) th=\(th) q=\(quality ?? "-")")
                } else if n < 400 { probe(n + 1) }
                else { ddWrite("DDSWIPE \(id) 20s 未起播 local=\(local) status=\(st) buf=\(String(format: "%.1f", buf))s dl=\(dl)") }
            }
        }
        probe(0)
    }
    #endif




    private func shouldFastStart(_ p: AVPlayer) -> Bool {

        guard UserDefaults.standard.bool(forKey: "douyin_faststart_v1"), fastURL != nil, vlc == nil, hdPlayer == nil, !url.isFileURL, let it = p.currentItem else { return false }
        if (it.asset as? AVURLAsset)?.url.isFileURL == true { return false }
        let buf = it.loadedTimeRanges.first.map { CMTimeGetSeconds($0.timeRangeValue.duration) } ?? 0
        return it.status != .readyToPlay || buf < 1
    }

    private func startFast(hd: AVPlayer) {
        guard let f = fastURL else { return }
        detachObservers()
        let resume = hd.currentTime()

        hd.isMuted = true
        hd.automaticallyWaitsToMinimizeStalling = true
        hd.currentItem?.preferredForwardBufferDuration = 0
        hd.play()
        hdPlayer = hd; hdVisible = false

        let low = AVPlayer(playerItem: AVPlayerItem(asset: DYMedia.asset(f)))
        low.automaticallyWaitsToMinimizeStalling = false
        if resume.seconds > 1 { low.seek(to: resume) }
        player = low
        attachObservers(low)
        isPlaying = true
        bindSeamlessAudio(to: low, initialPos: resume.seconds > 1 ? resume.seconds : nil, active: isActive, playing: true)
        low.rate = playRate
        fastT0 = Date()
        #if DEBUG
        logSwipeStart(low, fast: true)
        #endif
        watchdog(low)
        pollUpgrade(low, hd, 0)
    }


    private func bufferedAhead(_ it: AVPlayerItem, from target: Double) -> Double {
        for v in it.loadedTimeRanges {
            let r = v.timeRangeValue
            let s = r.start.seconds, e = (r.start + r.duration).seconds
            if target >= s - 0.05 && target <= e { return e - target }
        }
        return 0
    }

    private func pollUpgrade(_ low: AVPlayer, _ hd: AVPlayer, _ n: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard isActive, player === low, hdPlayer === hd else { return }
            if pictureInPicture.active { cancelUpgrade(); return }
            guard let it = hd.currentItem, it.status != .failed else { cancelUpgrade(); return }
            let t = low.currentTime().seconds
            if it.status == .readyToPlay, !seeking, bufferedAhead(it, from: t + 0.1) >= 1.5 {
                swapToHD(low, hd)
            } else if n < 160 {
                pollUpgrade(low, hd, n + 1)
            } else {
                cancelUpgrade()
            }
        }
    }

    private func swapToHD(_ low: AVPlayer, _ hd: AVPlayer) {
        let target = low.currentTime() + CMTime(seconds: 0.08, preferredTimescale: 600)
        hd.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { done in
            DispatchQueue.main.async {
                guard done, isActive, player === low, hdPlayer === hd else { return }
                hd.isMuted = true
                hd.rate = isPlaying ? playRate : 0

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    guard player === low, hdPlayer === hd else { return }
                    withAnimation(.easeInOut(duration: 0.15)) { hdVisible = true }
                    low.isMuted = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { finishUpgrade(low, hd) }
                }
            }
        }
    }


    private func finishUpgrade(_ low: AVPlayer, _ hd: AVPlayer) {
        guard player === low, hdPlayer === hd else { return }
        detachObservers()
        low.pause(); low.replaceCurrentItem(with: nil)
        player = hd
        attachObservers(hd)
        bindSeamlessAudio(to: hd, initialPos: hd.currentTime().seconds, active: isActive, playing: isPlaying)
        #if DEBUG
        ddWrite("DDUPGRADE \(id) 高清接管=\(String(format: "%.2f", Date().timeIntervalSince(fastT0)))s")
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if hdPlayer === hd { hdPlayer = nil; hdVisible = false }
        }
    }


    private func revertToHD() {
        guard let hd = hdPlayer, let low = player else { return }
        let t = low.currentTime()
        detachObservers()
        seamAudio.reset()
        low.pause(); low.replaceCurrentItem(with: nil)
        hd.pause(); hd.isMuted = true
        hd.seek(to: t)
        player = hd
        attachObservers(hd)
        bindSeamlessAudio(to: hd, initialPos: t.seconds, active: false, playing: false)
        hdPlayer = nil; hdVisible = false
    }

    private func cancelUpgrade() {
        guard let hd = hdPlayer else { return }
        hd.pause(); hd.replaceCurrentItem(with: nil)
        hdPlayer = nil; hdVisible = false
    }

    private func setupItemObservers(for item: AVPlayerItem?, player p: AVPlayer) {
        primeGeneration = UUID()
        primeObs?.invalidate(); primeObs = nil
        itemStatusObserver?.invalidate(); itemStatusObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        observedItem = item
        guard let item else { return }
        let videoID = id
        itemStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak p, weak item] observed, _ in
            guard observed.status == .readyToPlay else { return }
            DispatchQueue.main.async {
                guard let p, let item, observedPlayer === p, observedItem === item,
                      player === p, p.currentItem === item, self.id == videoID else { return }
                if !isActive { DYReadiness.mark(videoID) }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                              object: item, queue: .main) { [weak p, weak item] _ in
            MainActor.assumeIsolated {
                guard let p, let item, observedPlayer === p, observedItem === item,
                      p.currentItem === item, player === p,
                      self.id == videoID, canControlPlayback, isPlaying else { return }
                DYLiveModel.log("DDEND id=\(videoID.suffix(4)) autoNext=\(onEnded != nil) active=\(playbackIsActive)")
                if offlineContext?.localOnly != true, continueFromRemote(p) { return }
                noteSavedPlayback(completed: true)
                if completeOfflinePlayback() { return }
                if let onEnded { onEnded() }
                else {
                    p.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                        DispatchQueue.main.async {
                            guard canControlPlayback, isPlaying, player === p, p.currentItem === item else { return }
                            if seamAudio.isEngaged { seamAudio.loopToZero(rate: playRate, muted: outMuted) }
                            else if isPlaying { p.rate = playRate }
                        }
                    }
                }
            }
        }
    }

    private func detachObservers(from expected: AVPlayer? = nil) {
        if let expected {
            guard let observedPlayer, observedPlayer === expected else { return }
        }
        stallGuard?.invalidate(); stallGuard = nil; stallReasonGuard?.invalidate(); stallReasonGuard = nil
        primeGeneration = UUID()
        currentItemObserver?.invalidate(); currentItemObserver = nil
        itemStatusObserver?.invalidate(); itemStatusObserver = nil
        if let t = timeToken {
            observedPlayer?.removeTimeObserver(t)
            timeToken = nil
        }
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
        observedItem = nil
        observedPlayer = nil
        primeObs?.invalidate(); primeObs = nil
    }




    private func watchStalls(_ p: AVPlayer) {
        stallGuard?.invalidate()
        stallReasonGuard?.invalidate()
        stallGuard = p.observe(\.timeControlStatus, options: [.new]) { [weak p] pl, _ in
            DispatchQueue.main.async { [weak p] in
                guard let p, observedPlayer === p, player === p else { return }
                reportPlaybackWaiting(p.timeControlStatus == .waitingToPlayAtSpecifiedRate)
            }
            guard pl.timeControlStatus == .waitingToPlayAtSpecifiedRate, Self.isOverCautious(pl) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { unstall(pl) }
        }

        stallReasonGuard = p.observe(\.reasonForWaitingToPlay, options: [.new]) { pl, _ in
            guard pl.timeControlStatus == .waitingToPlayAtSpecifiedRate, Self.isOverCautious(pl) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { unstall(pl) }
        }
    }


    nonisolated static func isOverCautious(_ p: AVPlayer) -> Bool {
        p.reasonForWaitingToPlay == .toMinimizeStalls || p.reasonForWaitingToPlay == .evaluatingBufferingRate
    }

    private func unstall(_ p: AVPlayer, retry: Int = 0) {
        guard player === p, vlc == nil, playbackIsActive, isPlaying, !userPaused, !seeking,
              p.timeControlStatus == .waitingToPlayAtSpecifiedRate,
              p.reasonForWaitingToPlay == .toMinimizeStalls || p.reasonForWaitingToPlay == .evaluatingBufferingRate,
              p.currentItem?.status == .readyToPlay else { return }
        let buf = DYPlaybackTelemetry.bufferedAhead(p)
        guard buf >= 2 else {

            if retry < 20 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { unstall(p, retry: retry + 1) } }
            return
        }
        if seamAudio.mode == .fallbackAVPlayer || seamAudio.mode == .noAudio {
            p.isMuted = seamAudio.mode == .noAudio || outMuted
        }
        p.playImmediately(atRate: playRate)
        if seamAudio.isEngaged { seamAudio.setActive(true, isPlaying: true, rate: playRate, muted: outMuted) }
        unstallCount += 1
        if unstallCount <= 3 || unstallCount % 10 == 0 {
            DYLiveModel.log("DDUNSTALL \(id.suffix(6)) n=\(unstallCount) t=\(String(format: "%.1f", p.currentTime().seconds)) buf=\(String(format: "%.1f", buf))s why=\(p.reasonForWaitingToPlay == .toMinimizeStalls ? "怕卡" : "评估") waited=\(String(format: "%.1f", Double(retry) * 0.5))s 不等直接播")
        }
    }



    @State private var primeObs: NSKeyValueObservation?
    @State private var primeGeneration = UUID()
    private func primeFirstFrame(_ p: AVPlayer) {
        primeObs?.invalidate()
        primeObs = nil
        let generation = UUID()
        primeGeneration = generation
        guard let it = p.currentItem else { return }
        let videoID = id
        let start = offlineContext?.inLibrary != true
            ? initialResumePosition.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .zero
            : .zero
        func prime() {
            guard player === p, p.currentItem === it, self.id == videoID,
                  !isActive, p.rate == 0 else { return }


            let preroll = {
                DispatchQueue.main.async {
                    guard player === p, p.currentItem === it, self.id == videoID, !isActive, p.rate == 0,
                          p.status == .readyToPlay else { return }
                    p.preroll(atRate: 1) { _ in }
                }
            }
            if start == .zero { preroll() }
            else {
                let tol = CMTime(seconds: 0.5, preferredTimescale: 600)
                p.seek(to: start, toleranceBefore: tol, toleranceAfter: tol) { _ in preroll() }
            }
        }


        func markReady() {
            guard primeGeneration == generation, self.id == videoID, p.currentItem === it, !isActive else { return }
            DYReadiness.mark(videoID)
        }
        if it.status == .readyToPlay { markReady(); prime(); return }
        primeObs = it.observe(\.status, options: [.new]) { item, _ in
            guard item.status == .readyToPlay else { return }
            DispatchQueue.main.async {
                guard primeGeneration == generation, primeObs != nil else { return }
                primeObs?.invalidate(); primeObs = nil; markReady(); prime()
            }
        }
    }


    private func watchdog(_ p: AVPlayer, kicks: Int = 0) {


        let start = p.currentTime().seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
            guard playbackIsActive, isPlaying, player === p, !seeking, vlc == nil else { return }
            let failedNow = p.currentItem?.status == .failed
            let position = p.currentTime().seconds
            let waiting = offlineContext != nil && p.timeControlStatus == .waitingToPlayAtSpecifiedRate &&
                (!position.isFinite || position <= start + 0.02)
            let stuck = p.currentItem == nil || failedNow || position < 0.1 || waiting
            guard stuck else { return }
            let st = p.currentItem?.status.rawValue ?? -1
            let err = p.currentItem?.error.map { "\(($0 as NSError).domain)/\(($0 as NSError).code)" } ?? "-"
            let it = p.currentItem
            let ranges = (it?.loadedTimeRanges ?? []).map { r -> String in
                let v = r.timeRangeValue; return String(format: "%.1f-%.1f", v.start.seconds, CMTimeRangeGetEnd(v).seconds) }.joined(separator: ",")
            let reason = p.reasonForWaitingToPlay.map { $0.rawValue } ?? "-"
            let src = (it?.asset as? AVURLAsset)?.url.scheme ?? "-"
            DYLiveModel.log("DDSTARTDIAG \(id) status=\(st) err=\(err) host=\(url.host ?? "-") alt=\(altURL?.host ?? "-") retried=\(avRetried) src=\(src) tcs=\(p.timeControlStatus.rawValue) rate=\(p.rate) why=\(reason) keepUp=\(it?.isPlaybackLikelyToKeepUp ?? false) full=\(it?.isPlaybackBufferFull ?? false) empty=\(it?.isPlaybackBufferEmpty ?? false) loaded=[\(ranges)] pos=\(String(format: "%.2f", position))")




            if it?.status == .readyToPlay, p.timeControlStatus == .waitingToPlayAtSpecifiedRate, Self.isOverCautious(p),
               DYPlaybackTelemetry.bufferedAhead(p) >= 1, kicks < 2 {
                p.playImmediately(atRate: playRate)
                if seamAudio.isEngaged { seamAudio.setActive(true, isPlaying: true, rate: playRate, muted: outMuted) }
                DYLiveModel.log("DDSTARTDIAG \(id) kick-in-place n=\(kicks + 1) buf=\(String(format: "%.1f", DYPlaybackTelemetry.bufferedAhead(p)))s")
                watchdog(p, kicks: kicks + 1)
                return
            }
            if it?.status == .readyToPlay, p.rate == 0, p.timeControlStatus == .paused, it?.isPlaybackLikelyToKeepUp == true {
                DDAudioSessionGate.forceActive()
                p.playImmediately(atRate: playRate)
                seamAudio.setActive(true, isPlaying: true, rate: playRate, muted: outMuted)
                DYLiveModel.log("DDSTARTDIAG \(id) resume-in-place")
                watchdog(p)
                return
            }
            retryPlayback()
        }
    }



    private func watchFirstFrame(_ p: AVPlayer) {
        guard !ffFellBack, vlc == nil, player === p else { return }
        let tag = String(id.suffix(6))
        ffWatch.begin(.init(
            player: p,
            eligible: { playbackIsActive && isPlaying && !userPaused && !seeking && player === p && vlc == nil },
            layerShown: { layerReady },
            log: { DYLiveModel.log("DDFIRSTFRAME \(tag) \($0)") },
            fallback: { ms in
                guard !ffFellBack, player === p, vlc == nil else { return }
                ffFellBack = true
                let pos = p.currentTime().seconds
                let it = p.currentItem
                DYLiveModel.log("DDFIRSTFRAME \(tag) ms=\(ms) fallback=vlc st=\(it?.status.rawValue ?? -1) tcs=\(p.timeControlStatus.rawValue) t=\(String(format: "%.2f", pos)) buf=\(String(format: "%.1f", DYPlaybackTelemetry.bufferedAhead(p)))s size=\(Int(it?.presentationSize.width ?? 0))x\(Int(it?.presentationSize.height ?? 0))")
                startVLC(resumeAt: pos.isFinite && pos > 0.3 ? pos : 0)
            }))
    }


    private func applyAudioFloor(phase: String?, to: String?) {
        guard player != nil || vlc != nil else { return }


        let addressed = phase == DDAudioFloor.Phase.revoke.rawValue || to == id
        if !DDAudioFloor.may(id) || !addressed {
            guard playbackIsActive else { return }
            seamAudio.setMuted(true)
            player?.isMuted = true
            vlc?.mediaPlayer.audio?.isMuted = true
            DDAudioFloor.noteRevoked(id, engine: vlc != nil ? "vlc" : (seamAudio.isEngaged ? "engine" : "av"))
            return
        }
        guard playbackIsActive, isPlaying, !userPaused, !muted else { return }
        if let v = vlc { v.outputMuted = false; v.mediaPlayer.audio?.isMuted = false }
        else {
            seamAudio.setMuted(false)
            if seamAudio.mode == .fallbackAVPlayer { player?.isMuted = false }
        }
        noteAudioGrant()
    }


    private func noteAudioGrant() {
        guard !outMuted, playbackIsActive else { return }
        if let v = vlc {
            let base = Int(v.mediaPlayer.media?.statistics.playedAudioBuffers ?? 0)
            DDAudioFloor.noteGranted(id, engine: "vlc") { [weak v] in
                guard let v, let a = v.mediaPlayer.audio, !a.isMuted, a.volume > 0 else { return false }
                return Int(v.mediaPlayer.media?.statistics.playedAudioBuffers ?? 0) > base
            }
            return
        }
        guard let p = player else { return }
        let seam = seamAudio
        DDAudioFloor.noteGranted(id, engine: seam.isEngaged ? "engine" : "av") { [weak p] in
            guard let p else { return false }
            if seam.isEngaged {
                let hub = DDAudioEngineHub.shared
                return hub.activeOwner == seam.ownerID && hub.playerNode.isPlaying && hub.engine.mainMixerNode.outputVolume > 0
            }
            guard seam.mode == .fallbackAVPlayer, !p.isMuted, p.volume > 0, p.timeControlStatus == .playing else { return false }
            return p.currentItem?.tracks.contains { $0.assetTrack?.mediaType == .audio && $0.isEnabled } ?? false
        }
    }

    private func retryPlayback() {
        if avRetried {
            startVLC()
        } else {
            avRetried = true
            rebuild()
        }
    }

    private func retryInitialPlaybackAfterNetworkGrant() {
        guard isActive, canControlPlayback, !userPaused, !firstFrame, vlc == nil, let p = player else { return }
        guard let status = p.currentItem?.status, status == .failed || status == .unknown else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard isActive, canControlPlayback, !userPaused, !firstFrame, vlc == nil, player === p,
                  let status = p.currentItem?.status, status == .failed || status == .unknown else { return }
            let now = seamAudio.currentMediaTime ?? p.currentTime().seconds
            if now.isFinite, now > 1 { current = now }
            DYLiveModel.log("DDNET first-frame retry id=\(id.suffix(6))")
            rebuild()
        }
    }


    private var rebuildResumePosition: Double? {
        if offlineContext?.inLibrary == true { return pendingOfflineSeek ?? (firstFrame ? current : initialResumePosition) }
        let here = firstFrame ? current : (initialResumePosition ?? 0)
        guard here.isFinite, here > 1 else { return nil }
        if duration > 0, here > duration - 1 { return nil }
        return here
    }

    private func rebuild() {
        cancelUpgrade()
        teardownPlayerOnly()
        #if DEBUG
        ddWrite("DDREBUILD \(id) alt=\(altURL != nil)")
        #endif
        let source = offlineContext?.localOnly == true
            ? offlineContext?.localURL()
            : (altURL ?? url)
        guard let source else {
            if playbackIsActive { offlineContext?.onFailure() }
            return
        }


        let streamAsset = offlineContext?.localOnly == true ? nil : DYStream.reuseAsset(id: id)
        let item = makeItem(asset: streamAsset ?? DYMedia.asset(source))
        let p = AVPlayer(playerItem: item)
        p.automaticallyWaitsToMinimizeStalling = true
        player = p
        if let a = item.asset as? AVURLAsset {
            imgGen?.cancelAllCGImageGeneration()
            let gen = AVAssetImageGenerator(asset: DYStream.peekAsset(for: a))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 320, height: 180)
            gen.requestedTimeToleranceBefore = CMTime(seconds: 1.5, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 1.5, preferredTimescale: 600)
            imgGen = gen
        }
        attachObservers(p)
        ffWatch.attach(item)
        let localResume = rebuildResumePosition
        if let localResume {
            restorePosition(localResume, using: p)
            DYStreamStore.shared.setPlayhead(id, localResume)
        }
        DYLiveModel.log("DDREBUILD \(id.suffix(6)) resume=\(localResume.map { String(format: "%.1f", $0) } ?? "nil") src=\(streamAsset != nil ? "stream" : (source == altURL ? "alt" : source.isFileURL ? "file" : "url"))")
        isPlaying = true



        bindSeamlessAudio(to: p, initialPos: localResume, active: playbackIsActive, playing: true)
        p.rate = playRate
        watchdog(p)
        watchFirstFrame(p)

        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard player === p else { return }
            DYLiveModel.log("DDREBUILD \(id.suffix(6)) +3s t=\(String(format: "%.1f", p.currentTime().seconds)) ready=\(firstFrame) \(seamAudio.audioDiag())")
        }
    }








    private func kickIfOverCautious(_ p: AVPlayer, delays: [Double] = [0.25, 0.6, 1.2], why: String = "", seekGen gen: Int? = nil) {
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard gen == nil || gen == seekGen else { return }
                guard player === p, playbackIsActive, isPlaying, !userPaused, vlc == nil,
                      p.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                      Self.isOverCautious(p),
                      p.currentItem?.status == .readyToPlay else { return }
                let buf = DYPlaybackTelemetry.bufferedAhead(p)
                guard buf >= 2 else { return }
                p.playImmediately(atRate: playRate)
                DYLiveModel.log("DDKICK \(id.suffix(6))\(why) +\(delay)s buf=\(String(format: "%.1f", buf))s 跳过「怕卡」等待直接起播")
            }
        }
    }


    private func watchSeekStuck(_ p: AVPlayer, target: Double, gen: Int) {
        let from = p.currentTime().seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            guard gen == seekGen, player === p, canControlPlayback, isPlaying, !userPaused, !seeking, vlc == nil else { return }
            let now = p.currentTime().seconds
            guard p.timeControlStatus != .playing, now.isFinite, now <= from + 0.3 else { return }
            DYLiveModel.log("DDSEEKSTUCK \(id.suffix(6)) to=\(String(format: "%.1f", target)) t=\(String(format: "%.1f", now)) tcs=\(p.timeControlStatus.rawValue) why=\(p.reasonForWaitingToPlay?.rawValue ?? "-") buf=\(String(format: "%.1f", DYPlaybackTelemetry.bufferedAhead(p)))s → 落点重建 | \(DYStreamStore.shared.debugLine(forVideo: id))")
            current = target
            rebuild()
        }
    }

    private func resumeIfStolen(reason: String = "tick") {
        guard vlc == nil, let p = player, canControlPlayback, isPlaying, !userPaused else { return }

        guard DDAudioFloor.may(id) else { return }
        guard p.rate == 0, p.currentItem?.status == .readyToPlay else { return }
        DDAudioSessionGate.forceActive()
        if seamAudio.mode == .fallbackAVPlayer || seamAudio.mode == .noAudio {
            p.isMuted = seamAudio.mode == .noAudio || outMuted
            p.playImmediately(atRate: playRate)
        }
        seamAudio.setActive(true, isPlaying: true, rate: playRate, muted: outMuted)
        DYLiveModel.log("DDRESUME \(id) 音频会话被关后恢复 t=\(String(format: "%.2f", p.currentTime().seconds)) by=\(reason)")
    }

    private func pauseForBackground() {
        let behindOfflineLibrary = DDPlayback.shared.offlineLibraryPresented && offlineContext?.inLibrary != true
        if behindOfflineLibrary, DDRemoteOwner.instance == playbackID { clearRemote() }
        if !behindOfflineLibrary && !DDPlayback.shared.coverHold && pictureInPicture.keepsPlaybackOnExit {


            seamAudio.returnToNativeAudio(reason: "pip-exit")
            return
        }
        if !behindOfflineLibrary && DDPlayback.bgPlay { return }
        pauseInlineForBackground()
    }



    private func checkAfterKick(_ p: AVPlayer, from: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard canControlPlayback, isPlaying, !userPaused, !seeking, player === p, vlc == nil else { return }
            let now = p.currentTime().seconds
            guard p.timeControlStatus != .playing, now.isFinite, now <= from + 0.3 else { return }
            DYLiveModel.log("DDFGCHECK \(id.suffix(6)) 原地起播没动 tcs=\(p.timeControlStatus.rawValue) why=\(p.reasonForWaitingToPlay?.rawValue ?? "-") → 重建")
            current = from
            rebuild()
        }
    }

    private func checkAfterForeground(_ p: AVPlayer) {
        let from = seamAudio.currentMediaTime ?? p.currentTime().seconds
        if p.currentItem?.status == .failed {
            DYLiveModel.log("DDFGCHECK \(id.suffix(6)) item failed at=\(String(format: "%.1f", from)) → 重建")
            current = from; rebuild(); return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard canControlPlayback, isPlaying, !userPaused, !seeking, player === p, vlc == nil,
                  offlineContext?.inLibrary != true else {
                DYLiveModel.log("DDFGCHECK \(id.suffix(6)) skip ctl=\(canControlPlayback) playing=\(isPlaying) userPaused=\(userPaused) seeking=\(seeking) same=\(player === p) vlc=\(vlc != nil) t=\(String(format: "%.1f", p.currentTime().seconds)) tcs=\(p.timeControlStatus.rawValue)")
                return
            }
            let now = seamAudio.currentMediaTime ?? p.currentTime().seconds
            let failed = p.currentItem?.status == .failed
            let stuck = p.timeControlStatus != .playing && now.isFinite && now <= from + 0.3

            if !failed, stuck, p.currentItem?.status == .readyToPlay, DYPlaybackTelemetry.bufferedAhead(p) >= 2 {
                DDAudioSessionGate.forceActive()
                p.isMuted = outMuted
                p.playImmediately(atRate: playRate)
                seamAudio.setActive(true, isPlaying: true, rate: playRate, muted: outMuted)
                DYLiveModel.log("DDFGCHECK \(id.suffix(6)) from=\(String(format: "%.1f", from)) tcs=\(p.timeControlStatus.rawValue) why=\(p.reasonForWaitingToPlay?.rawValue ?? "-") buf=\(String(format: "%.1f", DYPlaybackTelemetry.bufferedAhead(p)))s → 原地起播")
                checkAfterKick(p, from: from)
                return
            }
            DYLiveModel.log("DDFGCHECK \(id.suffix(6)) from=\(String(format: "%.1f", from)) now=\(String(format: "%.1f", now)) tcs=\(p.timeControlStatus.rawValue) failed=\(failed) buf=\(String(format: "%.1f", DYPlaybackTelemetry.bufferedAhead(p)))s\(failed || stuck ? " → 重建" : "")")
            guard failed || stuck else { return }
            if from.isFinite, from > 1 { current = from }
            rebuild()
        }
    }

    private func pauseInlineForBackground() {
        if playbackIsActive, vlc == nil, player != nil { DYLiveModel.log("DDBGAUDIO \(id.suffix(6)) pause \(seamAudio.audioDiag())") }
        #if DEBUG
        ddWrite("DDBG pauseForBackground id=\(id) vlc=\(vlc != nil) av=\(player != nil) rate=\(player?.rate ?? -9) t=\(String(format: "%.1f", player?.currentTime().seconds ?? -1)) active=\(isActive)")
        #endif
        if let v = vlc, v.isPlaying {
            v.pause(); isPlaying = false
            savePosition(v.current)
        }
        if let p = player {
            let pos = seamAudio.currentMediaTime ?? p.currentTime().seconds
            if isPlaying || p.rate != 0 {
                seamAudio.pause()
                p.pause()
                isPlaying = false
                savePosition(pos)
            } else {
                seamAudio.pause()
            }
        }
        hdPlayer?.pause()
        #if DEBUG
        ddWrite("DDBG pauseForBackground id=\(id) vlc=\(vlc != nil) av=\(player != nil) rate=\(player?.rate ?? -9) t=\(String(format: "%.1f", player?.currentTime().seconds ?? -1)) active=\(isActive)")
        #endif
    }


    private func resumeAfterBackground() {
        #if DEBUG
        ddWrite("DDBG resumeAfterBackground id=\(id) active=\(isActive) av=\(player != nil) t=\(String(format: "%.1f", player?.currentTime().seconds ?? -1))")
        #endif


        guard canControlPlayback else { return }
        if pictureInPicture.active {
            userPaused = (player?.rate ?? 0) == 0
            isPlaying = !userPaused
        }
        pictureInPicture.returnToInline()
        if DDPlayback.bgPlay && isPlaying {
            if (try? AVAudioSession.sharedInstance().setActive(true)) != nil { DDAudioEngineHub.shared.clearInterruptionAfterForeground() }
            seamAudio.syncAfterForeground(rate: playRate, muted: outMuted)
            DYLiveModel.log("DDFGAUDIO \(id.suffix(6)) bgPlay \(seamAudio.audioDiag())")
            if vlc == nil, let p = player { checkAfterForeground(p) }
            return
        }
        guard DYResumePolicy.shouldResumeAfterBackground(userPaused: userPaused) else { return }
        if let v = vlc {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: DYLaunchMute.sessionOptions)
            try? AVAudioSession.sharedInstance().setActive(true)
            v.mediaPlayer.audio?.isMuted = outMuted
            v.resume(); isPlaying = true
            watchVLC(v)
            return
        }
        if let p = player {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: DYLaunchMute.sessionOptions)
            let sessionOK = (try? AVAudioSession.sharedInstance().setActive(true)) != nil
            if sessionOK { DDAudioSessionGate.invalidate(); DDAudioEngineHub.shared.clearInterruptionAfterForeground() }


            seamAudio.returnToNativeAudio(reason: "foreground")
            isPlaying = true
            seamAudio.play(rate: playRate, muted: outMuted)
            DYLiveModel.log("DDFGAUDIO \(id.suffix(6)) resume session=\(sessionOK) \(seamAudio.audioDiag())")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard player === p, canControlPlayback else { return }
                DYLiveModel.log("DDFGAUDIO \(id.suffix(6)) +2s t=\(String(format: "%.1f", p.currentTime().seconds)) \(seamAudio.audioDiag())")
            }
            hdPlayer?.play()
            if offlineContext != nil, p.currentItem?.status == .failed || !firstFrame { watchdog(p) }
            else { checkAfterForeground(p) }
        }
    }


    private func startVLC(resumeAt: Double? = nil) {
        cancelUpgrade()
        teardownPlayerOnly()

        let cached = resumeAt != nil ? DYVideoCache.localURL(id) : nil
        let source = offlineContext?.localOnly == true ? offlineContext?.localURL() : (cached ?? url)
        guard let source else {
            if playbackIsActive { offlineContext?.onFailure() }
            return
        }
        let v = VLCPlayerController()
        var restoreWithVLC = resumeAt.flatMap { $0 > 0.3 ? $0 : nil } ?? rebuildResumePosition
        if let restoreWithVLC { pendingOfflineSeek = restoreWithVLC; current = restoreWithVLC }
        v.onProgress = { [weak v] pos in
            guard let v, vlc === v, playbackIsActive else { return }
            if let target = restoreWithVLC, pos > 0.02 {
                restoreWithVLC = nil
                pendingOfflineSeek = nil
                v.seekTo(target)
                return
            }
            if !seeking && pendingOfflineSeek == nil { current = pos }
            if !firstFrame, pos > 0.02 { firstFrame = true }
            recordOfflinePosition(pos)
            if v.isPlaying, pos >= playbackRecordThreshold { noteSavedPlayback(completed: false) }
            refreshNowPlaying(pos)
            if playbackIsActive { noteNowPlaying(pos) }
            dmClockStore.sync(pos, playing: v.isPlaying && !seeking, rate: Double(v.mediaPlayer.rate))
            if !rateBoost, v.isPlaying, v.mediaPlayer.rate != Float(effectiveRate) { v.setRate(Float(effectiveRate)) }
            if v.duration > 0, v.duration != duration { duration = v.duration }
        }
        v.onEnd = { [weak v] in
            DispatchQueue.main.async {
                guard let v, vlc === v, canControlPlayback, isPlaying else { return }
                noteSavedPlayback(completed: true)
                if completeOfflinePlayback() { return }
                if let onEnded { onEnded() } else { v.seekTo(0); v.resume() }
            }
        }
        vlc = v
        vlcURL = source
        v.outputMuted = outMuted
        isPlaying = canControlPlayback && !userPaused
        if offlineContext != nil {
            v.onError = { [weak v] in
                guard let v else { return }
                failVLC(v)
            }
        }
        v.play(url: source, autoplay: isPlaying, headers: DYMedia.headers)
        if knownDuration > 0 { v.setKnownDuration(knownDuration) }
        watchVLC(v)
        #if DEBUG
        ddWrite("DDVLC takeover \(id)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { ddWrite("DDVLC \(id) t=\(v.current) playing=\(v.isPlaying)") }
        #endif
    }

    private func watchVLC(_ v: VLCPlayerController) {
        guard offlineContext != nil, playbackIsActive, isPlaying, v.current < 0.1 else { return }
        vlcDeadline?.cancel()
        vlcDeadline = Task { [weak v] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            if let v, v.current < 0.1 { failVLC(v) }
        }
    }

    private func failVLC(_ v: VLCPlayerController) {
        guard vlc === v, playbackIsActive, isPlaying, !userPaused else { return }
        vlcDeadline?.cancel()
        vlcDeadline = nil
        isPlaying = false
        v.mediaPlayer.pause()
        offlineContext?.onFailure()
    }

    private func completeOfflinePlayback() -> Bool {
        guard playbackIsActive, playingLocalFile else { return false }
        return offlineContext?.onFinished?() ?? false
    }

    private var playbackRecordThreshold: Double { min(1, max(0.1, duration * 0.1)) }

    private func noteSavedPlayback(completed: Bool) {
        guard offlineContext != nil, playbackIsActive, !seeking,
              completed ? !savedPlaybackCompleted : !savedPlaybackStarted else { return }
        let source = vlcURL ?? (player?.currentItem?.asset as? AVURLAsset)?.url
        guard let source, source.isFileURL, source == DYOfflineVideoStore.localURL(id) else { return }
        savedPlaybackStarted = true
        if completed { savedPlaybackCompleted = true }
        Task { await DYOfflineDownloads.shared.recordPlayback(of: id, completed: completed) }
    }

    private func resetPlayheadTracking(forceReport: Bool) {
        playbackReports.lastReportedStreamPlayhead = nil
        playbackReports.lastNowPlayingNote = nil
        playbackReports.lastReportedWaiting = nil
        playbackReports.lastTick = 0
        playbackReports.streamPlayheadVideoID = id
        if forceReport, playbackIsActive {
            DYStreamStore.shared.setPlayhead(id, player?.currentTime().seconds ?? current)
        }
    }

    private func noteNowPlaying(_ seconds: Double, force: Bool = false) {
        guard playbackIsActive,
              DYPlaybackWarmPolicy.shouldReportPlayhead(seconds: seconds, lastReported: playbackReports.lastNowPlayingNote,
                                                        force: force) else { return }
        playbackReports.lastNowPlayingNote = seconds
        DDNowPlaying.note(id, seconds, owner: playbackID)
    }

    private func reportPlaybackWaiting(_ waiting: Bool) {
        guard playbackIsActive,
              DYPlaybackWarmPolicy.shouldReportWaiting(waiting, lastReported: playbackReports.lastReportedWaiting) else { return }
        playbackReports.lastReportedWaiting = waiting
        DYVideoCache.shared.reportPlaybackWaiting(waiting)
    }

    private func reportStreamPlayhead(_ seconds: Double, force: Bool = false) {
        if playbackReports.streamPlayheadVideoID != id {
            playbackReports.streamPlayheadVideoID = id
            playbackReports.lastReportedStreamPlayhead = nil
            playbackReports.lastTick = 0
        }
        guard playbackIsActive,
              DYPlaybackWarmPolicy.shouldReportPlayhead(seconds: seconds, lastReported: playbackReports.lastReportedStreamPlayhead,
                                                        force: force) else { return }
        playbackReports.lastReportedStreamPlayhead = seconds
        DYStreamStore.shared.setPlayhead(id, seconds)
    }

    private func attachObservers(_ p: AVPlayer) {
        detachObservers()
        observedPlayer = p
        resetPlayheadTracking(forceReport: false)
        watchStalls(p)
        setupItemObservers(for: p.currentItem, player: p)
        currentItemObserver = p.observe(\.currentItem, options: [.new]) { [weak p] observedPlayer, _ in
            guard let p else { return }
            DispatchQueue.main.async {
                guard self.observedPlayer === p, player === p else { return }
                let item = observedPlayer.currentItem
                guard item !== self.observedItem else { return }
                self.resetPlayheadTracking(forceReport: false)
                if self.playbackIsActive, let position = p.currentTime().seconds as Double?, position.isFinite {
                    self.reportStreamPlayhead(position, force: true)
                }
                self.setupItemObservers(for: item, player: p)
            }
        }
        timeToken = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: DYPlaybackWarmPolicy.playbackClockInterval, preferredTimescale: 600), queue: .main) { [weak p] t in
            MainActor.assumeIsolated {
                // Queued callbacks from an old item or an off-screen prepared
                // player must not write UI, cache or handoff state.
                guard playbackIsActive, let p, observedPlayer === p, player === p,
                      p.currentItem === observedItem else { return }

                let pos = seamAudio.currentMediaTime ?? t.seconds
                if !seeking && pendingOfflineSeek == nil { current = pos }
                if !firstFrame, t.seconds > 0.02 { firstFrame = true }
                recordOfflinePosition(pos)
                if p.rate > 0, t.seconds >= playbackRecordThreshold { noteSavedPlayback(completed: false) }

                if isActive, !seeking, p.rate > 0, playbackReports.lastTick > 0.3, t.seconds + 0.12 < playbackReports.lastTick, t.seconds > 0.05 {
                    DYLiveModel.log("DDBACKJUMP \(id.suffix(6)) \(String(format: "%.2f→%.2f", playbackReports.lastTick, t.seconds))")
                }
                playbackReports.lastTick = t.seconds

                let waiting = player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
                reportPlaybackWaiting(waiting)

                if offlineContext?.localOnly != true, !headCompleted, t.seconds > 10, hadStagedHead {
                    headCompleted = true
                    Task { await DYVideoCache.shared.completeLong(id: id) }
                }

                noteNowPlaying(pos)
                reportStreamPlayhead(pos)
                dmClockStore.sync(pos, playing: isPlaying && p.rate > 0 && !seeking, rate: Double(playRate))
                refreshNowPlaying(pos)

                if seamAudio.mode == .fallbackAVPlayer, !rateBoost, p.rate > 0, p.rate != Float(effectiveRate), !AVPlayer.softRatePending {
                    seamAudio.setRate(Float(effectiveRate))
                }
                if let d = p.currentItem?.duration.seconds, d.isFinite, d > 0, d != duration { duration = d }

                if offlineContext?.localOnly != true, let h = headEndSeconds, h > 0, !continued {
                    if nextPlayer == nil, t.seconds > h - 4 { primeContinuation() }
                    if t.seconds >= h - 0.12, let np = nextPlayer, np.currentItem?.status == .readyToPlay {
                        DispatchQueue.main.async { if !continued { handOver(to: np, from: p, at: h, primed: true) } }
                    }

                    if isPlaying, !seeking, p.rate == 0, let np = nextPlayer, np.currentItem?.status == .readyToPlay {
                        stalledTicks += 1
                        if stalledTicks >= 4 {
                            let at = max(t.seconds, 0.5)
                            DispatchQueue.main.async { if !continued { handOver(to: np, from: p, at: at, primed: true) } }
                        }
                    } else {
                        stalledTicks = 0
                    }
                }
            }
        }
    }

    private func teardownPlayerOnly() {
        ffWatch.detach()
        detachObservers()
        pictureInPicture.invalidate()
        seamAudio.reset()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }



    private func clearRemote() {
        let c = MPRemoteCommandCenter.shared()
        [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.skipForwardCommand, c.skipBackwardCommand,
         c.changePlaybackPositionCommand, c.changePlaybackRateCommand].forEach { $0.removeTarget(nil); $0.isEnabled = false }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        DDRemoteOwner.instance = nil
    }

    private func bindRemote() {
        guard canControlPlayback else { return }
        guard DDPlayback.bgPlay else { clearRemote(); return }
        let c = MPRemoteCommandCenter.shared()
        DDRemoteOwner.instance = playbackID
        let now = { vlc?.current ?? seamAudio.currentMediaTime ?? player?.currentTime().seconds ?? current }
        func on(_ cmd: MPRemoteCommand, _ f: @escaping (MPRemoteCommandEvent) -> Void) {
            cmd.removeTarget(nil); cmd.isEnabled = true
            cmd.addTarget { e in
                DispatchQueue.main.async {
                    guard canControlPlayback, DDRemoteOwner.instance == playbackID else { return }
                    f(e)
                }
                return .success
            }
        }
        on(c.playCommand) { _ in if !isPlaying { togglePlay() } }
        on(c.pauseCommand) { _ in if isPlaying { togglePlay() } }
        on(c.togglePlayPauseCommand) { _ in togglePlay() }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        on(c.skipForwardCommand) { _ in seekTo(min(max(duration, 1), now() + 10)) }
        on(c.skipBackwardCommand) { _ in seekTo(max(0, now() - 10)) }
        on(c.changePlaybackPositionCommand) { e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { seekTo(e.positionTime) }
        }
        c.changePlaybackRateCommand.supportedPlaybackRates = [0.75, 1, 1.25, 1.5, 2]
        on(c.changePlaybackRateCommand) { e in
            if let e = e as? MPChangePlaybackRateCommandEvent {

                if e.playbackRate >= 2 { lockedBoost = true } else { lockedBoost = false; playbackRate = Double(e.playbackRate) }
            }
        }
        playbackReports.lastNowPlaying = -10
        refreshNowPlaying(now())
    }


    private func refreshNowPlaying(_ t: Double) {
        guard canControlPlayback, abs(t - playbackReports.lastNowPlaying) >= 1 else { return }
        playbackReports.lastNowPlaying = t

        guard DDPlayback.bgPlay else {
            if DDRemoteOwner.instance == playbackID { clearRemote() }
            return
        }
        if DDRemoteOwner.instance != playbackID { bindRemote(); return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title.isEmpty ? "ReTik" : title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: t,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playRate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
    }

    private func togglePlay() {
        guard canControlPlayback else { return }
        defer { playbackReports.lastNowPlaying = -10; refreshNowPlaying(vlc?.current ?? seamAudio.currentMediaTime ?? player?.currentTime().seconds ?? current) }
        if let v = vlc {
            if isPlaying { v.pause() } else { v.resume() }
            isPlaying = v.isPlaying; userPaused = !isPlaying
            dmClockStore.userToggle(v.current, playing: v.isPlaying, rate: 1)
            if userPaused && offlineContext?.inLibrary == true { savePosition(v.current) }
            return
        }
        guard let p = player else { return }
        if isPlaying {
            seamAudio.pause()
            isPlaying = false
        } else {
            isPlaying = true
            seamAudio.play(rate: playRate, muted: outMuted)
        }
        userPaused = !isPlaying
        let pos = seamAudio.currentMediaTime ?? p.currentTime().seconds
        dmClockStore.userToggle(pos, playing: isPlaying, rate: Double(playRate))
        if userPaused && offlineContext?.inLibrary == true { savePosition(pos) }
    }

    private func seekTo(_ pos: Double) {
        guard canControlPlayback else { return }
        DYLiveModel.log("DDSEEK id=\(id.suffix(4)) to=\(String(format: "%.1f", pos))/\(String(format: "%.1f", duration)) playing=\(isPlaying) seam=\(seamAudio.isEngaged) autoNext=\(onEnded != nil)")
        dmClockStore.seek(pos, playing: isPlaying, rate: Double(playRate))
        if let v = vlc {
            v.seekTo(pos); current = pos
            if offlineContext?.inLibrary == true { pendingOfflineSeek = nil; savePosition(pos) }
            return
        }
        if offlineContext?.inLibrary == true {
            pendingOfflineSeek = pos
            savePosition(pos)
        }
        seamAudio.prepareForSeek()


        if playbackIsActive {
            playbackReports.lastReportedStreamPlayhead = nil
            playbackReports.streamPlayheadVideoID = id
            reportStreamPlayhead(pos, force: true)
        }
        seekGen &+= 1
        let gen = seekGen
        let tol = CMTime(seconds: 0.5, preferredTimescale: 600)
        player?.seek(to: CMTime(seconds: pos, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol) { [weak player] done in
            guard done else { return }
            DispatchQueue.main.async {
                guard let player, self.player === player else { return }
                let landed = player.currentTime().seconds
                if pendingOfflineSeek == pos {
                    pendingOfflineSeek = nil
                    if canControlPlayback { savePosition(landed.isFinite ? landed : pos) }
                }
                guard canControlPlayback else { return }
                seamAudio.didFinishVideoSeek(landedSeconds: landed.isFinite ? landed : pos,
                                             resumePlaying: isPlaying, rate: playRate, muted: outMuted)

                if isPlaying, vlc == nil { kickIfOverCautious(player, delays: [0.3, 0.8, 1.5, 2.5, 4], why: " seek", seekGen: gen) }
                watchSeekStuck(player, target: pos, gen: gen)
            }
        }
        hdPlayer?.seek(to: CMTime(seconds: pos, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
        current = pos
    }

    private func requestPreview(_ time: Double) {
        guard let gen = imgGen else { return }
        let now = Date().timeIntervalSince1970
        guard now - lastPreviewAt > 0.15 else { return }
        lastPreviewAt = now
        gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: CMTime(seconds: time, preferredTimescale: 600))]) { _, cg, _, result, _ in
            if result == .succeeded, let cg {
                let img = UIImage(cgImage: cg)
                DispatchQueue.main.async { if seeking { previewImage = img } }
            }
        }
    }

    private func teardown() {
        primeGeneration = UUID()
        primeObs?.invalidate(); primeObs = nil
        stallGuard?.invalidate(); stallGuard = nil; stallReasonGuard?.invalidate(); stallReasonGuard = nil
        pictureInPicture.invalidate()

        let returnable = !isActive && hdPlayer == nil && vlc == nil && nextPlayer == nil && headEndSeconds == nil
        cancelUpgrade()
        vlcDeadline?.cancel()
        vlcDeadline = nil
        if let v = vlc {
            savePosition(v.current)
            v.onEnd = nil
            v.onProgress = nil
            v.onError = nil
            v.stop()
            vlc = nil
            vlcURL = nil
        }
        if let p = player { savePosition(seamAudio.currentMediaTime ?? p.currentTime().seconds) }
        seamAudio.reset()
        detachObservers()
        if let np = nextPlayer { np.pause(); np.replaceCurrentItem(with: nil); nextPlayer = nil }
        player?.pause()
        ffWatch.detach()
        layerReady = false

        if let p = player, returnable, returnPlayer?(p) == true {
            DYLiveModel.log("DDGIVEBACK \(id.suffix(6)) status=\(p.currentItem?.status.rawValue ?? -1)")
        } else {
            player?.replaceCurrentItem(with: nil)
        }
        player = nil
        imgGen?.cancelAllCGImageGeneration(); imgGen = nil
        isPlaying = false
    }

    private func fmt(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let t = Int(s); let h = t / 3600, m = t % 3600 / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}


#if DEBUG
enum DDLaunch { static let t0 = Date() }

func ddWrite(_ s: String) {
    let line = "\(Date()) \(s)\n"
    DDLogWriter.queue.async { DDLogWriter.append(line) }
}
#endif

struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    var fillWidth: Bool = true

    var onReady: (() -> Void)? = nil
    var pictureInPicture: DYPictureInPicture? = nil
    var pictureInPictureEnabled = false
    var onPictureInPictureClose: () -> Void = {}
    var onPictureInPictureUnavailable: () -> Void = {}
    func makeUIView(context: Context) -> PlayerUIView {
        let v = PlayerUIView(player: player)
        v.fillWidth = fillWidth
        v.onReady = onReady

        v.playerLayer.videoGravity = .resizeAspect
        v.watchSize()
        configurePictureInPicture(v)
        return v
    }
    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        if uiView.detached == nil, uiView.playerLayer.player !== player { uiView.playerLayer.player = player; uiView.watchSize() }
        uiView.fillWidth = fillWidth
        uiView.onReady = onReady
        uiView.applyGravity()
        configurePictureInPicture(uiView)
    }
    private func configurePictureInPicture(_ view: PlayerUIView) {
        view.pictureInPicture = pictureInPicture
        pictureInPicture?.attach(to: view.playerLayer, enabled: pictureInPictureEnabled,
                                 onBackgroundClose: onPictureInPictureClose,
                                 onUnavailable: onPictureInPictureUnavailable)
    }
}

final class PlayerUIView: UIView {
    weak var pictureInPicture: DYPictureInPicture?
    var fillWidth = true
    var onReady: (() -> Void)?
    private var readyObs: NSKeyValueObservation?

    var detached: AVPlayer?
    private var bgObs: [NSObjectProtocol] = []
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    init(player: AVPlayer) {
        super.init(frame: .zero)
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        backgroundColor = .black
        let nc = NotificationCenter.default
        bgObs = [
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in

                MainActor.assumeIsolated {
                    guard DDPlayback.bgPlay, let self, self.pictureInPicture?.keepsVideoLayer != true,
                          let p = self.playerLayer.player else { return }
                    p.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
                    self.detached = p; self.playerLayer.player = nil
                }
            },
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self, let p = self.detached else { return }
                self.playerLayer.player = p; self.detached = nil
            },
        ]
        readyObs = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { self?.applyGravity(); self?.onReady?() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { bgObs.forEach(NotificationCenter.default.removeObserver) }



    override func layoutSubviews() {
        super.layoutSubviews()
        applyGravity()
    }
    private var sizeObs: NSKeyValueObservation?
    func watchSize() {
        sizeObs = playerLayer.player?.currentItem?.observe(\.presentationSize, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applyGravity() }
        }
    }
    func applyGravity() {
        guard let size = playerLayer.player?.currentItem?.presentationSize, size.width > 1, size.height > 1,
              bounds.width > 1, bounds.height > 1 else { return }
        let video = size.width / size.height, screen = bounds.width / bounds.height


        let sameOrientation = DYVideoFit.sameOrientation(videoAspect: video, screenAspect: screen)
        let crop = 1 - min(video, screen) / max(video, screen)
        let g: AVLayerVideoGravity = DYVideoFit.presentation(fillWidth: fillWidth, videoAspect: video, screenAspect: screen) == .aspectFill ? .resizeAspectFill : .resizeAspect
        #if DEBUG
        if playerLayer.videoGravity != g {
            ddWrite("DDGRAVITY video=\(String(format: "%.2f", video)) screen=\(String(format: "%.2f", screen)) bounds=\(bounds.size) fill=\(fillWidth) same=\(sameOrientation) crop=\(String(format: "%.2f", crop)) -> \(g == .resizeAspectFill ? "FILL" : "FIT")")
        }
        #endif
        if playerLayer.videoGravity != g { playerLayer.videoGravity = g }
    }
}


extension AVPlayer {
    private static var softGen = 0

    static var softRatePending = false


    func softRate(_ r: Float, fadeOut: Double = 0.03, fadeIn: Double = 0.04) {
        AVPlayer.softGen += 1
        let gen = AVPlayer.softGen, wasPlaying = rate > 0, q = DispatchQueue.main
        AVPlayer.softRatePending = true
        let outSteps = max(3, Int(fadeOut / 0.006)), inSteps = max(4, Int(fadeIn / 0.006))
        for i in 1...outSteps {
            q.asyncAfter(deadline: .now() + fadeOut * Double(i) / Double(outSteps)) { [weak self] in
                if gen == AVPlayer.softGen { self?.volume = Float(outSteps - i) / Float(outSteps) }
            }
        }
        let switchAt = fadeOut + 0.005
        q.asyncAfter(deadline: .now() + switchAt) { [weak self] in
            AVPlayer.softRatePending = false
            guard let self, !(wasPlaying && self.rate == 0 && r > 0) else { return }
            self.rate = r
        }

        let inStart = switchAt + 0.185
        for i in 1...inSteps {
            q.asyncAfter(deadline: .now() + inStart + fadeIn * Double(i) / Double(inSteps)) { [weak self] in
                if gen == AVPlayer.softGen { self?.volume = Float(i) / Float(inSteps) }
            }
        }
    }
}



enum DYResumePolicy {
    static func shouldResumeAfterBackground(userPaused: Bool) -> Bool { !userPaused }
}



@MainActor enum DYBoostProbe {
    private static var link: CADisplayLink?
    private static var last: CFTimeInterval = 0
    private static var start: CFTimeInterval = 0
    private static var maxGap: CFTimeInterval = 0
    private static var drops = 0
    private static var label = ""
    private static weak var player: AVPlayer?
    private static var stallAt: [Int] = []
    private static var lastT: Double = -1
    private static var frozen = 0
    private static var frozenEarly = 0
    private static var maxJump: Double = 0
    private static let target = Tick()

    static func begin(_ what: String, mode: String, player p: AVPlayer?) {
        link?.invalidate()
        label = "\(what) mode=\(mode)"; player = p
        start = CACurrentMediaTime(); last = 0; maxGap = 0; drops = 0; stallAt = []; lastT = -1; frozen = 0; frozenEarly = 0; maxJump = 0
        let l = CADisplayLink(target: target, selector: #selector(Tick.tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { finish() }
    }
    fileprivate static func frame(_ ts: CFTimeInterval) {
        if last > 0 {
            let g = ts - last
            maxGap = max(maxGap, g)
            if g > 0.025 { drops += 1 }
        }
        last = ts
        if let p = player, p.timeControlStatus != .playing { stallAt.append(Int((ts - start) * 1000)) }
        if let p = player {
            let t = p.currentTime().seconds
            if lastT >= 0, last > 0 {
                let dt = t - lastT
                if dt <= 0.0001 {
                    frozen += 1
                    if ts - start < 0.3 { frozenEarly += 1 }
                }
                maxJump = max(maxJump, dt)
            }
            lastT = t
        }
    }
    private static func finish() {
        guard link != nil else { return }
        link?.invalidate(); link = nil
        let stall = stallAt.isEmpty ? "-" : "\(stallAt.first!)..\(stallAt.last!)ms(n=\(stallAt.count))"
        DYLiveModel.log("DDBOOST \(label) maxGap=\(Int(maxGap * 1000))ms drops=\(drops) notPlaying=\(stall) frozenFrames=\(frozen) early300=\(frozenEarly) maxStep=\(Int(maxJump * 1000))ms rate=\(player?.rate ?? -1)")
    }
    private final class Tick: NSObject {
        @objc func tick(_ l: CADisplayLink) { MainActor.assumeIsolated { DYBoostProbe.frame(l.timestamp) } }
    }
}



@MainActor final class DDPlaybackClock: ObservableObject {
    @Published var current: Double = 0
}

struct DDClockReader<Content: View>: View {
    @ObservedObject var clock: DDPlaybackClock
    @ViewBuilder let content: (Double) -> Content
    var body: some View { content(clock.current) }
}
