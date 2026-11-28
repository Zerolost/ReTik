







import Foundation
import AVFoundation
import CoreMedia
import AudioToolbox
#if canImport(UIKit)
import UIKit
#endif





struct DDAudioInterruptionGate: Equatable {
    enum Phase: Equatable {
        case clear
        case active
        case endedWithoutResume
    }
    var phase: Phase = .clear

    mutating func began() { phase = .active }

    mutating func ended(shouldResume: Bool) {
        guard phase == .active else { return }
        phase = shouldResume ? .clear : .endedWithoutResume
    }

    var allowsAutomaticStart: Bool { phase == .clear }

    mutating func explicitPlay() {
        if phase == .endedWithoutResume { phase = .clear }
    }
}





enum DDLoudness {
    static func compensationDB(rate: Float) -> Float {
        guard rate > 1.001 else { return 0 }
        return 1.6 * log2(rate)
    }
}


@MainActor
final class DDAudioEngineHub {
    static let shared = DDAudioEngineHub()

    let engine = AVAudioEngine()
    let playerNode = AVAudioPlayerNode()
    let timePitch = AVAudioUnitTimePitch()


    let loudness = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))

    private(set) var activeOwner: UUID?
    private var connectedFormat: AVAudioFormat?
    private var isMuted = false
    private var interruption = DDAudioInterruptionGate()
    var allowsAutomaticStart: Bool { interruption.allowsAutomaticStart }

    private init() {
        engine.attach(playerNode)
        engine.attach(timePitch)
        engine.attach(loudness)
        timePitch.rate = 1.0
        timePitch.pitch = 0.0
        timePitch.overlap = 8.0
        installObservers()
    }

    private func installObservers() {
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            MainActor.assumeIsolated {
                guard let self else { return }
                DYLiveModel.log("DDAUDIOINT \(type == .began ? "began" : "ended") resume=\(shouldResume) app=\(UIApplication.shared.applicationState.rawValue) owner=\(self.activeOwner != nil) gate=\(self.interruption.phase)")
                switch type {
                case .began:
                    self.interruption.began()
                    self.playerNode.pause()
                case .ended:
                    self.interruption.ended(shouldResume: shouldResume)
                default:
                    break
                }
            }
        }
        #endif

        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in

            MainActor.assumeIsolated {
                guard let self, self.activeOwner != nil, let fmt = self.connectedFormat else { return }
                self.reconnectGraph(format: fmt, force: true)
            }
        }
    }

    func acquire(owner: UUID, format: AVAudioFormat, rate: Float, muted: Bool) throws {

        playerNode.stop()
        activeOwner = owner
        reconnectGraph(format: format, force: false)
        timePitch.rate = max(0.25, min(4.0, rate))
        applyLoudness(rate: rate)
        setMuted(muted, owner: owner)
        try ensureRunning()
    }

    private func reconnectGraph(format: AVAudioFormat, force: Bool) {
        if !force, let cur = connectedFormat,
           cur.sampleRate == format.sampleRate,
           cur.channelCount == format.channelCount {
            return
        }
        let wasRunning = engine.isRunning
        if wasRunning { playerNode.stop() }
        engine.disconnectNodeOutput(playerNode)
        engine.disconnectNodeOutput(timePitch)
        engine.disconnectNodeOutput(loudness)
        engine.connect(playerNode, to: timePitch, format: format)
        engine.connect(timePitch, to: loudness, format: format)
        engine.connect(loudness, to: engine.mainMixerNode, format: format)
        connectedFormat = format
        if wasRunning, !engine.isRunning {
            try? engine.start()
        }
    }

    func ensureRunning() throws {
        #if canImport(UIKit)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: DYLaunchMute.sessionOptions)
        try? session.setActive(true)
        #endif
        if !engine.isRunning {
            try engine.start()
        }
    }


    private(set) var loudnessGainDB: Float = 0


    private func applyLoudness(rate: Float) {
        let r = (max(0.25, min(4.0, rate)) * 20).rounded() / 20
        let db = DDLoudness.compensationDB(rate: r)
        guard abs(db - loudnessGainDB) > 0.01 else { return }
        loudnessGainDB = db
        AudioUnitSetParameter(loudness.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, db, 0)
    }

    func setRate(_ rate: Float, owner: UUID) {
        guard activeOwner == owner else { return }
        timePitch.rate = max(0.25, min(4.0, rate))
        applyLoudness(rate: rate)
    }

    func setMuted(_ muted: Bool, owner: UUID) {
        guard activeOwner == owner else { return }
        isMuted = muted
        engine.mainMixerNode.outputVolume = muted ? 0.0 : 1.0
    }


    func noteExplicitPlaybackRequest() {
        interruption.explicitPlay()
    }




    func clearInterruptionAfterForeground() {
        guard interruption.phase != .clear else { return }
        DYLiveModel.log("DDAUDIOINT gate-cleared-on-foreground was=\(interruption.phase)")
        interruption = DDAudioInterruptionGate()
    }

    var gateDescription: String { "\(interruption.phase)" }

    func pause(owner: UUID) {
        guard activeOwner == owner else { return }
        if playerNode.isPlaying {
            playerNode.pause()
        }
    }


    func pauseAll() {
        if playerNode.isPlaying {
            playerNode.pause()
        }
        if engine.isRunning {
            engine.stop()
        }
    }

    func release(owner: UUID) {
        guard activeOwner == owner else { return }
        playerNode.stop()
        activeOwner = nil
        if engine.isRunning {
            engine.stop()
        }
    }

    var hardwareOutputLatency: Double {
        #if canImport(UIKit)
        return AVAudioSession.sharedInstance().outputLatency
        #else
        return engine.outputNode.presentationLatency
        #endif
    }


    func consumedSourceSeconds(owner: UUID) -> Double? {
        guard activeOwner == owner,
              let fmt = connectedFormat,
              fmt.sampleRate > 0,
              let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
            return nil
        }
        return Double(max(0, playerTime.sampleTime)) / fmt.sampleRate
    }
}



@MainActor
final class DDAudioStream {
    enum PrepState {
        case idle
        case ready
        case noAudio
        case unsupported
    }

    let asset: AVURLAsset
    private(set) var state: PrepState = .idle
    private(set) var pcmFormat: AVAudioFormat?
    private(set) var anchorMediaTime: Double = 0.0
    private(set) var reachedEOF = false

    private var audioTrack: AVAssetTrack?
    private var generator: AVSampleBufferGenerator?
    private var cursor: AVSampleCursor?
    private var converter: AVAudioConverter?
    private var packetQueue: [CMSampleBuffer] = []
    private var predecoded: [AVAudioPCMBuffer] = []
    private(set) var hasPoppedAny = false
    private var prepTask: Task<PrepState, Never>?
    private(set) var epoch: UInt64 = 0

    init(asset: AVURLAsset) {
        self.asset = asset
    }


    func prepareAndPrewarm(videoItem: AVPlayerItem? = nil, prewarm: Bool = true) async -> PrepState {
        if state != .idle {
            if state == .ready, let videoItem { Self.disableAudioTracks(on: videoItem) }
            return state
        }
        if let existing = prepTask {
            let s = await existing.value
            if s == .ready, let videoItem { Self.disableAudioTracks(on: videoItem) }
            return s
        }
        let task = Task<PrepState, Never> { @MainActor [weak self] in
            guard let self else { return .unsupported }
            return await self.doPrepare(videoItem: videoItem, prewarm: prewarm)
        }
        prepTask = task
        return await task.value
    }

    private func doPrepare(videoItem: AVPlayerItem?, prewarm: Bool) async -> PrepState {
        let startEpoch = epoch
        do {
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard !Task.isCancelled, epoch == startEpoch else { return .unsupported }
            guard let aTrack = tracks.first else {
                state = .noAudio
                return .noAudio
            }
            guard try await aTrack.load(.canProvideSampleCursors),
                  let sampleCursor = aTrack.makeSampleCursor(presentationTimeStamp: .zero),
                  let fmtDesc = try await aTrack.load(.formatDescriptions).first else {
                state = .unsupported
                return .unsupported
            }
            guard !Task.isCancelled, epoch == startEpoch else { return .unsupported }

            let srcFormat = AVAudioFormat(cmAudioFormatDescription: fmtDesc)

            let richest = CMAudioFormatDescriptionGetRichestDecodableFormat(fmtDesc)?.pointee.mASBD
            let outSR = (richest?.mSampleRate ?? 0) > 0 ? richest!.mSampleRate : srcFormat.sampleRate
            let rawCh = (richest?.mChannelsPerFrame ?? 0) > 0 ? richest!.mChannelsPerFrame : srcFormat.channelCount
            let outCh = max(1, min(2, rawCh))

            guard outSR > 0,
                  let outFormat = AVAudioFormat(standardFormatWithSampleRate: outSR, channels: outCh),
                  let audioConv = AVAudioConverter(from: srcFormat, to: outFormat) else {
                state = .unsupported
                return .unsupported
            }

            self.audioTrack = aTrack
            self.cursor = sampleCursor
            self.generator = AVSampleBufferGenerator(asset: asset, timebase: nil)
            self.pcmFormat = outFormat
            self.converter = audioConv
            self.anchorMediaTime = max(0, CMTimeGetSeconds(sampleCursor.presentationTimeStamp))
            self.state = .ready

            if let videoItem { Self.disableAudioTracks(on: videoItem) }


            guard prewarm else { return .ready }
            if let b1 = await decodeNextChunk(expectedEpoch: startEpoch) { predecoded.append(b1) }
            if let b2 = await decodeNextChunk(expectedEpoch: startEpoch) { predecoded.append(b2) }
            return .ready
        } catch {
            state = .unsupported
            return .unsupported
        }
    }


    static func enableAudioTracks(on item: AVPlayerItem) {
        for t in item.tracks where t.assetTrack?.mediaType == .audio && !t.isEnabled { t.isEnabled = true }
    }

    static func disableAudioTracks(on item: AVPlayerItem) {
        for t in item.tracks where t.assetTrack?.mediaType == .audio {
            if t.isEnabled { t.isEnabled = false }
        }
    }

    func seek(to seconds: Double) {
        guard state == .ready, let audioTrack else { return }
        epoch &+= 1
        packetQueue.removeAll()
        predecoded.removeAll()
        hasPoppedAny = false
        converter?.reset()
        reachedEOF = false

        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 60000)
        if let newCursor = audioTrack.makeSampleCursor(presentationTimeStamp: target) {
            let refresh = newCursor.samplesRequiredForDecoderRefresh
            if refresh > 0 {
                _ = newCursor.stepInDecodeOrder(byCount: -Int64(min(refresh, 2)))
            }
            self.cursor = newCursor
            self.anchorMediaTime = max(0, CMTimeGetSeconds(newCursor.presentationTimeStamp))
        }
    }

    func popNextBuffer() async -> AVAudioPCMBuffer? {
        hasPoppedAny = true
        if !predecoded.isEmpty {
            return predecoded.removeFirst()
        }
        return await decodeNextChunk(expectedEpoch: epoch)
    }

    private func decodeNextChunk(expectedEpoch: UInt64) async -> AVAudioPCMBuffer? {
        guard state == .ready,
              epoch == expectedEpoch,
              let generator, let cursor, let converter, let pcmFormat else { return nil }

        if packetQueue.isEmpty && !reachedEOF {
            let batch = generator.makeBatch()
            var fetched: [CMSampleBuffer] = []
            let batchPackets = 22
            for _ in 0..<batchPackets {
                let req = AVSampleBufferRequest(start: cursor)
                req.direction = .forward
                req.preferredMinSampleCount = 1
                req.maxSampleCount = 1
                guard let sb = try? generator.makeSampleBuffer(for: req, addTo: batch) else {
                    reachedEOF = true
                    break
                }
                fetched.append(sb)
                if cursor.stepInDecodeOrder(byCount: 1) == 0 {
                    reachedEOF = true
                    break
                }
            }
            if fetched.isEmpty {
                reachedEOF = true
            } else {
                do {
                    try await batch.makeDataReady()
                } catch {
                    return nil
                }
                guard epoch == expectedEpoch else { return nil }
                packetQueue.append(contentsOf: fetched)
            }
        }

        guard !packetQueue.isEmpty else { return nil }

        let srcFormat = converter.inputFormat

        let frameCap = AVAudioFrameCount((packetQueue.count + 4) * 2048)
        guard let pcmBuf = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCap) else { return nil }

        let hitEOF = reachedEOF
        var convErr: NSError?
        _ = converter.convert(to: pcmBuf, error: &convErr) { [weak self] _, outStatus in
            guard let self else {
                outStatus.pointee = .noDataNow
                return nil
            }
            while !self.packetQueue.isEmpty {
                let sb = self.packetQueue.removeFirst()
                guard let dataBuf = CMSampleBufferGetDataBuffer(sb) else { continue }



                let totalLen = CMBlockBufferGetDataLength(dataBuf)
                guard totalLen > 0 else { continue }
                var contiguous = [UInt8](repeating: 0, count: totalLen)
                let copied = contiguous.withUnsafeMutableBytes { raw -> OSStatus in
                    guard let base = raw.baseAddress else { return kCMBlockBufferStructureAllocationFailedErr }
                    return CMBlockBufferCopyDataBytes(dataBuf, atOffset: 0, dataLength: totalLen, destination: base)
                }
                guard copied == kCMBlockBufferNoErr else { continue }

                var descBytes = 0
                CMSampleBufferGetAudioStreamPacketDescriptions(sb, allocatedSize: 0, packetDescriptionsOut: nil,
                                                               packetDescriptionsSizeNeededOut: &descBytes)
                let pktCount = max(1, descBytes / MemoryLayout<AudioStreamPacketDescription>.stride)
                let comp = AVAudioCompressedBuffer(format: srcFormat,
                                                   packetCapacity: AVAudioPacketCount(pktCount),
                                                   maximumPacketSize: totalLen)
                contiguous.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { memcpy(comp.data, base, totalLen) }
                }
                comp.byteLength = UInt32(totalLen)
                if descBytes > 0, let descs = comp.packetDescriptions {
                    CMSampleBufferGetAudioStreamPacketDescriptions(sb, allocatedSize: descBytes,
                                                                   packetDescriptionsOut: descs,
                                                                   packetDescriptionsSizeNeededOut: nil)
                    comp.packetCount = AVAudioPacketCount(pktCount)
                } else {
                    comp.packetDescriptions?.pointee = AudioStreamPacketDescription(
                        mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(totalLen)
                    )
                    comp.packetCount = 1
                }
                outStatus.pointee = .haveData
                return comp
            }

            outStatus.pointee = (hitEOF && self.packetQueue.isEmpty) ? .endOfStream : .noDataNow
            return nil
        }

        return pcmBuf.frameLength > 0 ? pcmBuf : nil
    }

    func cancel() {
        epoch &+= 1
        prepTask?.cancel()
        prepTask = nil
        packetQueue.removeAll()
        predecoded.removeAll()
    }
}



@MainActor
final class DDAudioPreloadPool {
    static let shared = DDAudioPreloadPool()
    private var byID: [String: DDAudioStream] = [:]
    private var byAsset: [ObjectIdentifier: String] = [:]

    func prewarm(id: String, asset: AVURLAsset, item: AVPlayerItem) {

        guard DDSeamlessController.engineWanted, byID[id] == nil else { return }
        let stream = DDAudioStream(asset: asset)
        byID[id] = stream
        byAsset[ObjectIdentifier(asset)] = id
        Task { @MainActor in
            _ = await stream.prepareAndPrewarm(videoItem: item)
        }
    }

    func take(for asset: AVURLAsset) -> DDAudioStream? {
        guard let id = byAsset.removeValue(forKey: ObjectIdentifier(asset)),
              let stream = byID.removeValue(forKey: id) else { return nil }
        return stream
    }

    func discard(id: String) {
        guard let stream = byID.removeValue(forKey: id) else { return }
        byAsset.removeValue(forKey: ObjectIdentifier(stream.asset))
        stream.cancel()
    }

    func clear() {
        for (_, s) in byID { s.cancel() }
        byID.removeAll()
        byAsset.removeAll()
    }
}



@MainActor
final class DDSeamlessController {
    enum Mode {
        case preparing
        case engaged
        case noAudio
        case fallbackAVPlayer
    }

    let ownerID = UUID()
    private(set) var mode: Mode = .preparing
    var isEngaged: Bool { mode == .engaged }

    private var stream: DDAudioStream?
    private weak var videoPlayer: AVPlayer?
    private var itemStatusObs: NSKeyValueObservation?
    private var itemTracksObs: NSKeyValueObservation?

    private var feedTask: Task<Void, Never>?
    private var syncTimer: Timer?
    private var bindGen: UInt64 = 0
    private var pendingBuffers = 0
    private let maxBufferedChunks = 8

    private(set) var targetRate: Float = 1.0
    private var wantPlaying = false
    private var isMuted = false
    var onBackgroundEnded: (() -> Void)?






    private var handoffAllowed = false
    private var handoffGen: UInt64 = 0
    private var handoffPending = false

    private let handoffNativeFallbackDelay: Double = 0.35






    nonisolated static var engineWanted: Bool { false }
    nonisolated static var handoffWanted: Bool { false }
    nonisolated static var plainNativeRate: Bool { true }


    func bind(player: AVPlayer, initialPosition: Double?, isActive: Bool, isPlaying: Bool, rate: Float, muted: Bool,
              useEngine: Bool = DDSeamlessController.engineWanted, engineHandoff: Bool = false) {
        reset()
        bindGen &+= 1
        let gen = bindGen

        self.videoPlayer = player
        self.targetRate = max(0.25, rate)
        self.wantPlaying = isActive && isPlaying
        self.isMuted = muted
        self.mode = .preparing
        #if DEBUG
        ddWrite("DDSEAM bind engine=\(useEngine) handoff=\(engineHandoff) rate=\(rate)")
        #endif

        if !useEngine {
            mode = .fallbackAVPlayer
            handoffAllowed = engineHandoff
            if let asset = player.currentItem?.asset as? AVURLAsset {
                DDAudioPreloadPool.shared.take(for: asset)?.cancel()
            }
            if let it = player.currentItem { DDAudioStream.enableAudioTracks(on: it) }
            player.isMuted = !wantPlaying || muted
            if wantPlaying { player.rate = targetRate } else { player.pause() }
            return
        }


        player.isMuted = true

        guard let item = player.currentItem,
              let asset = item.asset as? AVURLAsset else {
            mode = .fallbackAVPlayer
            player.isMuted = !isActive || muted
            return
        }

        let audioStream = DDAudioPreloadPool.shared.take(for: asset) ?? DDAudioStream(asset: asset)
        self.stream = audioStream


        itemStatusObs = item.observe(\.status, options: [.initial, .new]) { [weak self] it, _ in
            guard it.status == .readyToPlay else { return }
            DispatchQueue.main.async {
                guard let self, self.bindGen == gen, self.mode == .engaged else { return }
                DDAudioStream.disableAudioTracks(on: it)
            }
        }
        itemTracksObs = item.observe(\.tracks, options: [.new]) { [weak self] it, _ in
            DispatchQueue.main.async {
                guard let self, self.bindGen == gen, self.mode == .engaged else { return }
                DDAudioStream.disableAudioTracks(on: it)
            }
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let prep = await audioStream.prepareAndPrewarm(videoItem: item)
            guard self.bindGen == gen, let vp = self.videoPlayer else { return }

            switch prep {
            case .ready:
                self.mode = .engaged
                vp.isMuted = true
                if let it = vp.currentItem { DDAudioStream.disableAudioTracks(on: it) }
                let curPos = initialPosition ?? vp.currentTime().seconds
                if curPos.isFinite, curPos > 0.15 {
                    audioStream.seek(to: curPos)
                }
                if self.wantPlaying {
                    self.startEngagedPlayback()
                }
            case .noAudio:
                self.mode = .noAudio
                vp.isMuted = true
                if self.wantPlaying { vp.rate = self.targetRate }
            case .unsupported, .idle:
                self.mode = .fallbackAVPlayer
                if let it = vp.currentItem { DDAudioStream.enableAudioTracks(on: it) }
                vp.isMuted = !self.wantPlaying || self.isMuted
                if self.wantPlaying { vp.rate = self.targetRate }
            }
        }
    }

    func setActive(_ active: Bool, isPlaying: Bool, rate: Float, muted: Bool) {
        targetRate = max(0.25, rate)
        isMuted = muted
        wantPlaying = active && isPlaying

        if !active {
            stopEngineOutput()
            videoPlayer?.isMuted = true
            videoPlayer?.pause()

            if engagedByHandoff {
                engagedByHandoff = false
                mode = .fallbackAVPlayer
                itemTracksObs?.invalidate(); itemTracksObs = nil
                if let it = videoPlayer?.currentItem { DDAudioStream.enableAudioTracks(on: it) }
            }
            return
        }

        switch mode {
        case .preparing:
            videoPlayer?.isMuted = true
            if wantPlaying { videoPlayer?.rate = targetRate }
        case .engaged:
            videoPlayer?.isMuted = true
            if let it = videoPlayer?.currentItem { DDAudioStream.disableAudioTracks(on: it) }
            if wantPlaying {
                if let vp = videoPlayer, let stream {
                    let vSec = vp.currentTime().seconds
                    if !stream.hasPoppedAny && vSec < 0.15 {

                    } else if vSec.isFinite {
                        stream.seek(to: vSec)
                    }
                }
                startEngagedPlayback()
            }
        case .noAudio:
            videoPlayer?.isMuted = true
            if wantPlaying { videoPlayer?.rate = targetRate }
        case .fallbackAVPlayer:
            videoPlayer?.isMuted = muted
            if wantPlaying, let vp = videoPlayer, abs(vp.rate - targetRate) > 0.001 { vp.rate = targetRate }
        }
    }


    func setRate(_ newRate: Float) {
        guard newRate > 0 else {
            pause()
            return
        }
        targetRate = newRate
        switch mode {
        case .engaged:
            DDAudioEngineHub.shared.setRate(newRate, owner: ownerID)
            if wantPlaying { videoPlayer?.rate = newRate }
        case .preparing, .noAudio:
            if wantPlaying { videoPlayer?.rate = newRate }
        case .fallbackAVPlayer:
            guard wantPlaying, let vp = videoPlayer else { return }
            if handoffPending {

                if handoffNativeFallen, abs(vp.rate - newRate) > 0.001 { vp.softRate(newRate) }
                return
            }
            if vp.rate > 0, abs(vp.rate - newRate) < 0.001 { return }
            if handoffAllowed, vp.rate > 0 { beginEngineHandoff() }
            else if Self.plainNativeRate { vp.rate = newRate }
            else { vp.softRate(newRate) }
        }
    }



    private var handoffNativeFallen = false
    private var engagedByHandoff = false


    private func cancelHandoff() {
        let wasPending = handoffPending
        handoffGen &+= 1
        handoffPending = false
        handoffNativeFallen = false
        if wasPending, mode == .fallbackAVPlayer, DDAudioEngineHub.shared.activeOwner == ownerID {
            syncTimer?.invalidate(); syncTimer = nil
            pendingBuffers = 0
            DDAudioEngineHub.shared.release(owner: ownerID)
        }
    }




    @discardableResult
    func returnToNativeAudio(reason: String) -> Bool {
        guard mode == .fallbackAVPlayer || (mode == .engaged && engagedByHandoff) else { return false }
        let wasPending = handoffPending
        let wasEngaged = mode == .engaged
        guard wasPending || wasEngaged else { return false }
        let heard = currentMediaTime
        if wasPending { cancelHandoff() }
        if wasEngaged {
            stopEngineOutput()
            engagedByHandoff = false
            mode = .fallbackAVPlayer
            itemTracksObs?.invalidate(); itemTracksObs = nil
        }
        guard let vp = videoPlayer else { return true }
        if let it = vp.currentItem { DDAudioStream.enableAudioTracks(on: it) }
        vp.isMuted = isMuted
        if wantPlaying, abs(vp.rate - targetRate) > 0.001 { vp.rate = targetRate }
        DYLiveModel.log("DDSEAM back-to-native reason=\(reason) engaged=\(wasEngaged) pending=\(wasPending) rate=\(targetRate) v=\(String(format: "%.2f", vp.currentTime().seconds)) a=\(heard.map { String(format: "%.2f", $0) } ?? "-")")
        return true
    }

    private func beginEngineHandoff() {
        guard let vp = videoPlayer, let item = vp.currentItem, let asset = item.asset as? AVURLAsset else {
            handoffAllowed = false
            videoPlayer?.softRate(targetRate)
            return
        }
        cancelHandoff()
        handoffPending = true
        let hGen = handoffGen, gen = bindGen
        let audioStream = stream ?? DDAudioPreloadPool.shared.take(for: asset) ?? DDAudioStream(asset: asset)
        stream = audioStream
        let started = CACurrentMediaTime()

        DispatchQueue.main.asyncAfter(deadline: .now() + handoffNativeFallbackDelay) { [weak self] in
            guard let self, self.handoffGen == hGen, self.handoffPending, self.wantPlaying,
                  let vp = self.videoPlayer else { return }
            self.handoffNativeFallen = true
            DYLiveModel.log("DDSEAM handoff slow → native rate \(self.targetRate)")
            if abs(vp.rate - self.targetRate) > 0.001 { vp.softRate(self.targetRate) }
        }

        feedTask?.cancel()
        feedTask = Task { @MainActor [weak self] in

            let prep = await audioStream.prepareAndPrewarm(prewarm: false)
            guard let self, self.handoffGen == hGen, self.bindGen == gen, self.mode == .fallbackAVPlayer else { return }
            guard prep == .ready, let fmt = audioStream.pcmFormat else {

                DYLiveModel.log("DDSEAM handoff unavailable prep=\(prep)")
                self.handoffAllowed = false
                self.abortHandoff(hGen)
                return
            }
            await self.completeEngineHandoff(stream: audioStream, format: fmt, hGen: hGen, gen: gen, started: started)
        }
    }


    private func abortHandoff(_ hGen: UInt64) {
        guard handoffGen == hGen, handoffPending else { return }
        cancelHandoff()
        if wantPlaying, let vp = videoPlayer, abs(vp.rate - targetRate) > 0.001 { vp.softRate(targetRate) }
    }

    private func completeEngineHandoff(stream: DDAudioStream, format: AVAudioFormat,
                                       hGen: UInt64, gen: UInt64, started: CFTimeInterval) async {
        let hub = DDAudioEngineHub.shared
        func live() -> Bool {
            handoffGen == hGen && bindGen == gen && wantPlaying && mode == .fallbackAVPlayer && videoPlayer != nil
        }
        guard live(), hub.allowsAutomaticStart, let vp = videoPlayer else { abortHandoff(hGen); return }
        pendingBuffers = 0

        let nativeRate = Double(max(vp.rate, 0.25))
        do {
            try hub.acquire(owner: ownerID, format: format, rate: Float(nativeRate), muted: isMuted)
        } catch {
            handoffAllowed = false
            abortHandoff(hGen)
            return
        }


        let lead = max(0.02, min(0.12, hub.timePitch.latency))
        stream.seek(to: vp.currentTime().seconds + (lead + 0.05) * nativeRate)
        let epoch = stream.epoch

        await enqueueOneChunk(gen: gen, streamEpoch: epoch)
        guard live(), pendingBuffers > 0, hub.activeOwner == ownerID else { abortHandoff(hGen); return }


        let wait = (stream.anchorMediaTime - vp.currentTime().seconds) / nativeRate - lead
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(min(wait, 0.5) * 1_000_000_000)) }
        guard live(), hub.activeOwner == ownerID else { abortHandoff(hGen); return }
        try? hub.ensureRunning()
        hub.playerNode.play()
        try? await Task.sleep(nanoseconds: UInt64(lead * 1_000_000_000))
        guard live(), hub.activeOwner == ownerID else { abortHandoff(hGen); return }


        guard let vpNow = videoPlayer, let item = vpNow.currentItem else { abortHandoff(hGen); return }
        DDAudioStream.disableAudioTracks(on: item)
        vpNow.isMuted = true
        hub.setRate(targetRate, owner: ownerID)
        hub.setMuted(isMuted, owner: ownerID)
        vpNow.rate = targetRate
        mode = .engaged
        engagedByHandoff = true
        handoffPending = false
        handoffNativeFallen = false
        itemTracksObs = item.observe(\.tracks, options: [.new]) { [weak self] it, _ in
            DispatchQueue.main.async {
                guard let self, self.bindGen == gen, self.mode == .engaged else { return }
                DDAudioStream.disableAudioTracks(on: it)
            }
        }
        let drift = vpNow.currentTime().seconds - (currentMediaTime ?? .nan)
        DYLiveModel.log("DDSEAM handoff done in \(Int((CACurrentMediaTime() - started) * 1000))ms rate=\(targetRate) wait=\(Int(wait * 1000))ms drift=\(Int(drift * 1000))ms")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.mode == .engaged, let vp = self.videoPlayer, let a = self.currentMediaTime else { return }
            DYLiveModel.log("DDSEAM handoff +1s drift=\(Int((vp.currentTime().seconds - a) * 1000))ms rate=\(vp.rate)")
        }
        startSyncLoop()
        await feedLoop(stream: stream, gen: gen, streamEpoch: epoch)
    }

    private func feedLoop(stream: DDAudioStream, gen: UInt64, streamEpoch: UInt64) async {
        while !Task.isCancelled && bindGen == gen && stream.epoch == streamEpoch {
            if pendingBuffers < maxBufferedChunks && !stream.reachedEOF {
                await enqueueOneChunk(gen: gen, streamEpoch: streamEpoch)
            } else {
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        switch mode {
        case .engaged:
            videoPlayer?.isMuted = true
            DDAudioEngineHub.shared.setMuted(muted, owner: ownerID)
        case .preparing, .noAudio:
            videoPlayer?.isMuted = true
        case .fallbackAVPlayer:
            videoPlayer?.isMuted = muted
        }
    }

    func play(rate: Float, muted: Bool) {
        targetRate = max(0.25, rate)
        isMuted = muted
        wantPlaying = true

        switch mode {
        case .engaged:
            videoPlayer?.isMuted = true
            let hub = DDAudioEngineHub.shared
            if hub.activeOwner == ownerID {
                hub.noteExplicitPlaybackRequest()
            }
            if hub.activeOwner == ownerID, pendingBuffers > 0, hub.allowsAutomaticStart {
                try? hub.ensureRunning()
                hub.setRate(targetRate, owner: ownerID)
                hub.setMuted(muted, owner: ownerID)
                if shouldPlayAudioNow() { hub.playerNode.play() }
                videoPlayer?.rate = targetRate
                startSyncLoop()
            } else {
                if let vSec = videoPlayer?.currentTime().seconds, vSec.isFinite {
                    stream?.seek(to: vSec)
                }
                startEngagedPlayback()
            }
        case .preparing, .noAudio:
            videoPlayer?.isMuted = true
            videoPlayer?.rate = targetRate
        case .fallbackAVPlayer:
            if let it = videoPlayer?.currentItem { DDAudioStream.enableAudioTracks(on: it) }
            videoPlayer?.isMuted = muted
            videoPlayer?.rate = targetRate
        }
    }


    func audioDiag() -> String {
        let hub = DDAudioEngineHub.shared
        let vp = videoPlayer
        let tracks = vp?.currentItem?.tracks.filter { $0.assetTrack?.mediaType == .audio } ?? []
        let s = AVAudioSession.sharedInstance()
        return "mode=\(mode) handoff=\(engagedByHandoff) want=\(wantPlaying) owner=\(hub.activeOwner == ownerID) engine=\(hub.engine.isRunning) node=\(hub.playerNode.isPlaying) pend=\(pendingBuffers) gate=\(hub.gateDescription) vMuted=\(vp?.isMuted.description ?? "-") vRate=\(vp?.rate ?? -1) tcs=\(vp?.timeControlStatus.rawValue ?? -1) aTracks=\(tracks.filter(\.isEnabled).count)/\(tracks.count) cat=\(s.category.rawValue.replacingOccurrences(of: "AVAudioSessionCategory", with: "")) other=\(s.isOtherAudioPlaying) route=\(s.currentRoute.outputs.map(\.portType.rawValue).joined(separator: "+"))"
    }

    func pause() {
        wantPlaying = false
        cancelHandoff()
        syncTimer?.invalidate()
        DDAudioEngineHub.shared.pause(owner: ownerID)
        videoPlayer?.pause()
    }


    func prepareForSeek() {
        guard mode == .engaged else { return }
        feedTask?.cancel()
        if DDAudioEngineHub.shared.activeOwner == ownerID {
            DDAudioEngineHub.shared.playerNode.stop()
        }
        pendingBuffers = 0
    }

    func didFinishVideoSeek(landedSeconds: Double, resumePlaying: Bool, rate: Float, muted: Bool) {
        targetRate = max(0.25, rate)
        isMuted = muted
        wantPlaying = resumePlaying
        guard mode == .engaged, let stream else { return }
        stream.seek(to: landedSeconds)
        if wantPlaying {
            startEngagedPlayback()
        }
    }

    func loopToZero(rate: Float, muted: Bool) {
        didFinishVideoSeek(landedSeconds: 0, resumePlaying: true, rate: rate, muted: muted)
    }


    func syncAfterForeground(rate: Float, muted: Bool) {
        targetRate = max(0.25, rate)
        isMuted = muted
        guard mode == .engaged, let vp = videoPlayer else { return }
        if DDPlayback.bgPlay, wantPlaying, let aSec = currentMediaTime {
            vp.seek(to: CMTime(seconds: aSec, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.wantPlaying else { return }
                    vp.rate = self.targetRate
                }
            }
        } else if wantPlaying {
            play(rate: targetRate, muted: muted)
        }
    }

    var currentMediaTime: Double? {
        guard mode == .engaged,
              let stream,
              let consumed = DDAudioEngineHub.shared.consumedSourceSeconds(owner: ownerID) else {
            return nil
        }
        let hub = DDAudioEngineHub.shared
        let heard = stream.anchorMediaTime + consumed - hub.timePitch.latency - hub.loudness.latency - hub.hardwareOutputLatency * Double(targetRate)
        return max(0, heard)
    }

    private func startEngagedPlayback() {
        guard mode == .engaged,
              let stream,
              let fmt = stream.pcmFormat,
              let vp = videoPlayer else { return }

        feedTask?.cancel()
        pendingBuffers = 0
        let gen = bindGen
        let streamEpoch = stream.epoch

        do {
            try DDAudioEngineHub.shared.acquire(owner: ownerID, format: fmt, rate: targetRate, muted: isMuted)
        } catch {

            mode = .fallbackAVPlayer
            if let it = vp.currentItem { DDAudioStream.enableAudioTracks(on: it) }
            vp.isMuted = isMuted
            if wantPlaying { vp.rate = targetRate }
            return
        }

        vp.isMuted = true
        let likelyReady = vp.currentItem?.isPlaybackLikelyToKeepUp == true
        if wantPlaying {
            if likelyReady { vp.pause() } else { vp.rate = targetRate }
        }

        feedTask = Task { @MainActor [weak self] in
            guard let self else { return }

            await self.enqueueOneChunk(gen: gen, streamEpoch: streamEpoch)
            await self.enqueueOneChunk(gen: gen, streamEpoch: streamEpoch)
            guard self.bindGen == gen, self.wantPlaying,
                  DDAudioEngineHub.shared.activeOwner == self.ownerID else { return }
            if self.shouldPlayAudioNow(), DDAudioEngineHub.shared.allowsAutomaticStart {
                try? DDAudioEngineHub.shared.ensureRunning()
                DDAudioEngineHub.shared.playerNode.play()

                if likelyReady {
                    let delayNs = UInt64(max(0, min(0.10, DDAudioEngineHub.shared.timePitch.latency)) * 1_000_000_000)
                    if delayNs > 0 { try? await Task.sleep(nanoseconds: delayNs) }
                }
            }
            guard self.bindGen == gen, self.wantPlaying else { return }
            self.videoPlayer?.rate = self.targetRate
            self.startSyncLoop()
            await self.feedLoop(stream: stream, gen: gen, streamEpoch: streamEpoch)
        }
    }

    private func enqueueOneChunk(gen: UInt64, streamEpoch: UInt64) async {
        guard bindGen == gen, let stream, stream.epoch == streamEpoch else { return }
        guard let buf = await stream.popNextBuffer(),
              bindGen == gen,
              stream.epoch == streamEpoch,
              DDAudioEngineHub.shared.activeOwner == ownerID else { return }

        pendingBuffers += 1
        DDAudioEngineHub.shared.playerNode.scheduleBuffer(buf) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.bindGen == gen, self.stream?.epoch == streamEpoch else { return }
                self.pendingBuffers = max(0, self.pendingBuffers - 1)
            }
        }
    }

    private func shouldPlayAudioNow() -> Bool {
        guard wantPlaying else { return false }

        if DDPlayback.bgPlay && UIApplication.shared.applicationState == .background { return true }
        guard let vp = videoPlayer else { return false }
        return vp.timeControlStatus == .playing || (vp.currentItem?.isPlaybackLikelyToKeepUp == true)
    }

    private func startSyncLoop() {
        syncTimer?.invalidate()
        syncTimer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncTick()
            }
        }
    }

    private func syncTick() {
        guard mode == .engaged, wantPlaying, let stream else { return }
        let hub = DDAudioEngineHub.shared
        guard hub.activeOwner == ownerID else { return }
        guard hub.allowsAutomaticStart else { return }


        if DDPlayback.bgPlay && UIApplication.shared.applicationState == .background {
            if !hub.playerNode.isPlaying && pendingBuffers > 0 {
                try? hub.ensureRunning()
                hub.playerNode.play()
            } else if stream.reachedEOF && pendingBuffers == 0 {
                onBackgroundEnded?()
            }
            return
        }

        guard let vp = videoPlayer else { return }


        if vp.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            if hub.playerNode.isPlaying { hub.playerNode.pause() }
            return
        }
        if !hub.playerNode.isPlaying && pendingBuffers > 0 {
            try? hub.ensureRunning()
            hub.playerNode.play()
        }

        guard hub.playerNode.isPlaying, let audioSec = currentMediaTime else { return }
        let videoSec = vp.currentTime().seconds
        guard videoSec.isFinite else { return }
        let drift = videoSec - audioSec



        if abs(vp.rate - targetRate) > 0.002 { vp.rate = targetRate }
        if abs(drift) > 0.5 {

            prepareForSeek()
            didFinishVideoSeek(landedSeconds: videoSec, resumePlaying: true, rate: targetRate, muted: isMuted)
            return
        }
        let nudge = abs(drift) > 0.03 ? Float(max(-0.03, min(0.03, drift * 0.5))) : 0
        hub.setRate(targetRate * (1 + nudge), owner: ownerID)
    }

    private func stopEngineOutput() {
        cancelHandoff()
        feedTask?.cancel()
        feedTask = nil
        syncTimer?.invalidate()
        syncTimer = nil
        pendingBuffers = 0
        DDAudioEngineHub.shared.release(owner: ownerID)
    }

    func reset() {
        bindGen &+= 1
        wantPlaying = false
        stopEngineOutput()
        itemStatusObs?.invalidate(); itemStatusObs = nil
        itemTracksObs?.invalidate(); itemTracksObs = nil

        if engagedByHandoff, let it = videoPlayer?.currentItem { DDAudioStream.enableAudioTracks(on: it) }
        engagedByHandoff = false
        handoffAllowed = false
        stream?.cancel()
        stream = nil
        videoPlayer = nil
        mode = .preparing
    }
}
