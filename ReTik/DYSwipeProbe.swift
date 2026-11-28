import QuartzCore
import Foundation



@MainActor
enum DYSwipeProbe {
    private static var liftAt: CFTimeInterval = 0
    private static var activeAt: CFTimeInterval = 0
    private static var rateAt: CFTimeInterval = 0
    private static var playingAt: CFTimeInterval = 0
    private static var id = ""
    private static var link: CADisplayLink?
    private static var lastFrame: CFTimeInterval = 0
    private static var maxGap: CFTimeInterval = 0
    private static var drops = 0
    private static let target = Tick()

    static func lift() {
        liftAt = CACurrentMediaTime(); activeAt = 0; rateAt = 0; playingAt = 0
        maxGap = 0; drops = 0; lastFrame = 0
        link?.invalidate()
        let l = CADisplayLink(target: target, selector: #selector(Tick.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { finish(moved: nil) }
    }
    static func active(_ vid: String) { id = vid; if activeAt == 0 { activeAt = CACurrentMediaTime() } }
    static func rate() { if rateAt == 0 { rateAt = CACurrentMediaTime() } }
    static func playing() { if playingAt == 0 { playingAt = CACurrentMediaTime() } }
    static func moved() { finish(moved: CACurrentMediaTime()) }


    private static var marks: [(t: CFTimeInterval, s: String)] = []
    static func mark(_ text: String) {
        let now = CACurrentMediaTime()
        marks.append((now, text))
        if marks.count > 200 { marks.removeFirst(100) }
    }

    fileprivate static func frame(_ ts: CFTimeInterval) {
        if lastFrame > 0 {
            let gap = ts - lastFrame
            maxGap = max(maxGap, gap)
            if gap > 0.034 {
                drops += 1
                let from = ts - gap - 0.02
                let near = marks.filter { $0.t >= from && $0.t <= ts }.map { "\(Int(($0.t - from) * 1000)):\($0.s)" }
                DYLiveModel.log("DDLONGFRAME gap=\(Int(gap * 1000))ms marks=\(near.joined(separator: " | "))")
            }
        }
        lastFrame = ts
    }

    private static func finish(moved: CFTimeInterval?) {
        guard link != nil, liftAt > 0 else { return }
        link?.invalidate(); link = nil
        func ms(_ a: CFTimeInterval, _ b: CFTimeInterval) -> String { a > 0 && b > 0 ? String(Int((b - a) * 1000)) : "-" }
        let m = moved ?? 0
        DYLiveModel.log("DDSWIPET \(id) lift→active=\(ms(liftAt, activeAt)) active→rate=\(ms(activeAt, rateAt)) rate→playing=\(ms(rateAt, playingAt)) playing→move=\(ms(playingAt, m)) total=\(ms(liftAt, m))ms maxGap=\(Int(maxGap * 1000))ms drops=\(drops)")
        liftAt = 0
    }

    private final class Tick: NSObject {
        @objc func tick(_ l: CADisplayLink) { MainActor.assumeIsolated { DYSwipeProbe.frame(l.timestamp) } }
    }
}

import AVFoundation
import UIKit




@MainActor enum DDAudioKeepAlive {
    private static var engine: AVAudioEngine?
    private static var observers: [NSObjectProtocol] = []
    private static var wanted = false
    private static let lifecycle: [NSObjectProtocol] = {
        let nc = NotificationCenter.default
        return [
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DYLiveModel.log("DDLIFE background now=\(DDNowPlaying.id.suffix(6))@\(String(format: "%.1f", DDNowPlaying.time))"); stop() }
            },
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DYLiveModel.log("DDLIFE foreground now=\(DDNowPlaying.id.suffix(6))@\(String(format: "%.1f", DDNowPlaying.time))") }
            },
            nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { if wanted { start() } }
            },
        ]
    }()

    private static let queue = DispatchQueue(label: "retik.keepalive", qos: .userInitiated)
    private static var starting = false
    private static var generation = 0

    static func start() {
        _ = lifecycle
        wanted = true
        guard UIApplication.shared.applicationState != .background else { return }
        if let engine {
            if !engine.isRunning { queue.async { try? engine.start() } }
            return
        }
        guard !starting else { return }
        starting = true
        let gen = generation
        let t0 = CACurrentMediaTime()
        queue.async {
            let e = AVAudioEngine()
            let fmt = e.outputNode.inputFormat(forBus: 0)
            var failure: String?
            if fmt.sampleRate > 0, fmt.channelCount > 0 {
                let src = AVAudioSourceNode(format: fmt) { silence, _, _, abl in
                    for b in UnsafeMutableAudioBufferListPointer(abl) { if let p = b.mData { memset(p, 0, Int(b.mDataByteSize)) } }
                    silence.pointee = true
                    return noErr
                }
                e.attach(src)
                e.connect(src, to: e.mainMixerNode, format: fmt)
                do { try e.start() } catch { failure = error.localizedDescription }
            } else { failure = "no-format" }
            let ms = Int((CACurrentMediaTime() - t0) * 1000)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    starting = false
                    if let failure { DYLiveModel.log("DDKEEPALIVE start-fail \(failure)"); return }
                    guard gen == generation, wanted, engine == nil,
                          UIApplication.shared.applicationState != .background else {
                        queue.async { e.stop() }
                        return
                    }
                    attach(e, format: fmt, ms: ms)
                }
            }
        }
    }

    private static func attach(_ e: AVAudioEngine, format fmt: AVAudioFormat, ms: Int) {
        engine = e
        DYLiveModel.log("DDKEEPALIVE on rate=\(Int(fmt.sampleRate)) ch=\(fmt.channelCount) 输出=\(DDAudioSessionGate.routeName) start=\(ms)ms")
        let nc = NotificationCenter.default

        observers = [
            nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { _ in
                MainActor.assumeIsolated { stop(); start() }
            },
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
                let ended = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
                MainActor.assumeIsolated { if ended, let engine, !engine.isRunning { queue.async { try? engine.start() } } }
            },
        ]
    }


    static func release() { wanted = false; stop() }

    static func stop() {
        generation += 1
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let e = engine { queue.async { e.stop() } }
        engine = nil
    }
}


@MainActor
enum DDAudioSessionGate {
    private static var active = false
    static func ensureActive() {
        let s = AVAudioSession.sharedInstance()
        if active, s.category == .playback { return }
        try? s.setCategory(.playback, options: DYLaunchMute.sessionOptions)
        try? s.setActive(true)
        active = true
        DDAudioKeepAlive.start()
    }


    static func forceActive() {
        active = false
        ensureActive()
    }

    static func invalidate() { active = false }



    static let lostNotification = Notification.Name("DDAudioSessionMaybeLost")
    private static var lostAt = Date.distantPast

    static var recentlyLost: Bool { Date().timeIntervalSince(lostAt) < 4 }

    static var routeName: String {
        AVAudioSession.sharedInstance().currentRoute.outputs.map { "\($0.portType.rawValue)" }.joined(separator: "+")
    }




    static func noteVLCStopping() {
        let base = DDAudioSessionGuard.passedForeign, blocked0 = DDAudioSessionGuard.blocked
        DYLiveModel.log("DDROUTE 直播卡停播 输出=\(routeName) floor=\(DDAudioFloor.owner?.suffix(6) ?? "-") ep=\(DDAudioFloor.epoch)")
        for delay in [0.15, 0.3, 0.6, 1.0, 1.6, 2.5, 3.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if DDAudioSessionGuard.blocked != blocked0 {
                    DYLiveModel.log("DDROUTE 停播关会话已拦下 +\(Int(delay * 1000))ms floor=\(DDAudioFloor.owner?.suffix(6) ?? "-")")
                }
                guard DDAudioSessionGuard.passedForeign != base else { return }
                lostAt = Date()
                invalidate()
                DYLiveModel.log("DDROUTE 停播真的关掉了会话 +\(Int(delay * 1000))ms → 补救当前出声页 floor=\(DDAudioFloor.owner?.suffix(6) ?? "-")")
                NotificationCenter.default.post(name: lostNotification, object: nil)
            }
        }
    }
}


import MachO



enum DYThreadGuard {
    static let limit = 300
    nonisolated(unsafe) private(set) static var last = 0
    static var pressured: Bool { last >= limit }
    @discardableResult
    static func sample() -> Int {
        var list: thread_act_array_t?
        var n: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &n) == KERN_SUCCESS, let list else { return last }
        for i in 0..<Int(n) { mach_port_deallocate(mach_task_self_, list[i]) }
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(n) * MemoryLayout<thread_act_t>.stride))
        last = Int(n)
        return last
    }
}

enum DYMemoryProbe {
    static var footprintMB: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<Int32>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1024 / 1024
    }
}
