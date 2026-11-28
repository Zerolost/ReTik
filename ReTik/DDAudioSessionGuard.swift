import AVFoundation
import ObjectiveC
import UIKit









enum DDAudioSessionGuard {
    nonisolated(unsafe) private static var foreground = true
    nonisolated(unsafe) private static var allowDepth = 0
    nonisolated(unsafe) private static var installed = false
    private static let lock = NSLock()

    static func install() {
        lock.lock(); defer { lock.unlock() }
        guard !installed else { return }
        installed = true
        swap(NSSelectorFromString("setActive:withOptions:error:"), NSSelectorFromString("dd_setActive:withOptions:error:"))
        swap(NSSelectorFromString("setActive:error:"), NSSelectorFromString("dd_setActive:error:"))
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in setForeground(false) }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in setForeground(true) }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in setForeground(true) }
    }

    private static func swap(_ a: Selector, _ b: Selector) {
        guard let m1 = class_getInstanceMethod(AVAudioSession.self, a),
              let m2 = class_getInstanceMethod(AVAudioSession.self, b) else { return }
        method_exchangeImplementations(m1, m2)
    }

    private static func setForeground(_ v: Bool) { lock.lock(); foreground = v; lock.unlock() }


    static func allowDeactivate(_ body: () -> Void) {
        lock.lock(); allowDepth += 1; lock.unlock()
        body()
        lock.lock(); allowDepth -= 1; lock.unlock()
    }





    static func permitsDeactivate() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if allowDepth > 0 { return true }
        return !foreground && !UserDefaults.standard.bool(forKey: "douyin_bg_play_v1")
    }
    static func isOwn() -> Bool { lock.lock(); defer { lock.unlock() }; return allowDepth > 0 }

    nonisolated(unsafe) static var blocked = 0

    nonisolated(unsafe) static var passedForeign = 0
}

extension AVAudioSession {
    @objc(dd_setActive:withOptions:error:) dynamic func dd_setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
        if !active, !DDAudioSessionGuard.permitsDeactivate() {
            DDAudioSessionGuard.blocked += 1
            DYLiveModel.log("DDAUDIOGUARD 拦下前台关闭音频会话（多半是 VLC 停播） n=\(DDAudioSessionGuard.blocked)")
            return
        }
        if !active, !DDAudioSessionGuard.isOwn() {
            DDAudioSessionGuard.passedForeign += 1
            DYLiveModel.log("DDAUDIOGUARD 放行第三方关闭（后台、未开后台播放） n=\(DDAudioSessionGuard.passedForeign)")
        }
        try dd_setActive(active, options: options)
    }

    @objc(dd_setActive:error:) dynamic func dd_setActive(_ active: Bool) throws {
        if !active, !DDAudioSessionGuard.permitsDeactivate() {
            DDAudioSessionGuard.blocked += 1
            DYLiveModel.log("DDAUDIOGUARD 拦下前台关闭音频会话 n=\(DDAudioSessionGuard.blocked)")
            return
        }
        if !active, !DDAudioSessionGuard.isOwn() { DDAudioSessionGuard.passedForeign += 1 }
        try dd_setActive(active)
    }
}
