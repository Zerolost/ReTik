import Foundation
import QuartzCore








@MainActor
enum DDAudioFloor {
    struct Token: Equatable { let id: String; let epoch: Int }
    enum Phase: String { case revoke, commit, cancel }

    static let changed = Notification.Name("DDAudioFloorChanged")

    private(set) static var epoch = 0
    private(set) static var leaving: (from: String, to: String)?


    private static var blocked: Set<String> = []

    private static var back: String?
    private(set) static var owner: String?

    private static var lastFrom: (id: String, until: CFTimeInterval)?
    static let raceGuard: CFTimeInterval = 1.0

    private static var switchAt: CFTimeInterval = 0
    private static var grantedKey: Token?

    static func may(_ id: String) -> Bool {
        if leaving != nil { return !blocked.contains(id) }
        if let f = lastFrom, f.id == id, CACurrentMediaTime() < f.until { return false }
        return true
    }
    static func token(_ id: String) -> Token? { may(id) ? Token(id: id, epoch: epoch) : nil }
    static func valid(_ t: Token?) -> Bool {
        guard let t else { return false }
        return t.epoch == epoch && may(t.id)
    }
    static var sinceSwitch: Int { switchAt > 0 ? Int((CACurrentMediaTime() - switchAt) * 1000) : -1 }


    static func revoke(from: String, to: String) {
        epoch += 1
        if leaving == nil { blocked = []; back = from; switchAt = CACurrentMediaTime() }
        blocked.insert(to)
        if from != back { blocked.insert(from) }
        leaving = (from, to); owner = nil; lastFrom = nil
        DYLiveModel.log("DDFLOOR ep=\(epoch) lift-revoke from=\(from.suffix(6)) to=\(to.suffix(6))")
        post(.revoke, from: from, to: to)
        let ep = epoch

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if epoch == ep, leaving != nil { DYLiveModel.log("DDFLOOR ep=\(ep) stale 2s 未提交也未取消 from=\(from.suffix(6)) to=\(to.suffix(6))") }
        }
    }


    static func commit(_ id: String, via: String) {
        if leaving == nil, owner == id { return }
        let from = leaving != nil ? back : owner
        if leaving == nil { switchAt = CACurrentMediaTime() }
        epoch += 1
        leaving = nil; owner = id; blocked = []; back = nil
        lastFrom = from.flatMap { $0 == id ? nil : ($0, CACurrentMediaTime() + raceGuard) }
        DYLiveModel.log("DDFLOOR ep=\(epoch) commit to=\(id.suffix(6)) from=\(from?.suffix(6) ?? "-") via=\(via) +\(sinceSwitch)ms")
        post(.commit, from: from, to: id)
    }


    static func cancel(_ why: String) {
        guard let l = leaving, let b = back else { return }
        epoch += 1
        leaving = nil; owner = b; lastFrom = nil; blocked = []; back = nil
        DYLiveModel.log("DDFLOOR ep=\(epoch) cancel back=\(b.suffix(6)) drop=\(l.to.suffix(6)) why=\(why) +\(sinceSwitch)ms")
        post(.cancel, from: l.to, to: b)
    }

    private static func post(_ phase: Phase, from: String?, to: String) {
        NotificationCenter.default.post(name: changed, object: nil,
                                        userInfo: ["phase": phase.rawValue, "from": from ?? "", "to": to, "epoch": epoch])
    }


    static func noteRevoked(_ id: String, engine: String) {
        DYLiveModel.log("DDFLOOR ep=\(epoch) revoked id=\(id.suffix(6)) engine=\(engine) +\(sinceSwitch)ms")
    }



    static func noteGranted(_ id: String, engine: String, heard: @escaping () -> Bool) {
        let key = Token(id: id, epoch: epoch)
        guard grantedKey != key, may(id) else { return }
        grantedKey = key
        let ep = epoch, g0 = CACurrentMediaTime()
        DYLiveModel.log("DDFLOOR ep=\(ep) granted id=\(id.suffix(6)) engine=\(engine) +\(sinceSwitch)ms")
        Task { @MainActor in
            for _ in 0..<150 {
                if epoch != ep { DYLiveModel.log("DDFLOOR ep=\(ep) out-abort id=\(id.suffix(6)) engine=\(engine) 已切走"); return }
                if heard() {
                    DYLiveModel.log("DDFLOOR ep=\(ep) out id=\(id.suffix(6)) engine=\(engine) +\(sinceSwitch)ms grant→out=\(Int((CACurrentMediaTime() - g0) * 1000))ms")
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            DYLiveModel.log("DDFLOOR ep=\(ep) out-timeout id=\(id.suffix(6)) engine=\(engine) 3s 内没看到输出")
        }
    }
}
