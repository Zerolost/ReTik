import AVFoundation
import Foundation






final class DYSeenHistory: @unchecked Sendable {
    static let shared = DYSeenHistory()
    static let cap = 5000


    static let enabled = true

    private let lock = NSLock()
    private var scope = ""
    private var order: [String] = []
    private var set: Set<String> = []
    private var dirty = false
    private var saveScheduled = false
    private let io = DispatchQueue(label: "retik.seen-history", qos: .utility)

    private init() {}

    private static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("seen-history", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func currentScope() -> String {
        let uid = UserDefaults.standard.string(forKey: "retik_account_current_v1") ?? ""
        return uid.isEmpty ? "guest" : uid.filter { $0.isLetter || $0.isNumber }
    }


    private func ensureScope() {
        let s = Self.currentScope()
        guard s != scope else { return }
        if dirty { writeNow() }
        scope = s
        let f = Self.dir.appendingPathComponent(s + ".txt")
        let ids = (try? String(contentsOf: f, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        order = Array(ids.suffix(Self.cap))
        set = Set(order)
        dirty = false
    }


    func mark(_ id: String) {
        guard !id.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        ensureScope()
        guard set.insert(id).inserted else { return }
        order.append(id)
        if order.count > Self.cap {
            let drop = order.count - Self.cap
            for old in order.prefix(drop) { set.remove(old) }
            order.removeFirst(drop)
        }
        dirty = true
        scheduleSave()
    }

    func contains(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        ensureScope()
        return set.contains(id)
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        ensureScope()
        return order.count
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        ensureScope()
        order = []; set = []; dirty = true
        writeNow()
    }


    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        io.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            self.saveScheduled = false
            if self.dirty { self.writeNow() }
        }
    }


    private func writeNow() {
        let f = Self.dir.appendingPathComponent(scope + ".txt")
        try? order.joined(separator: "\n").write(to: f, atomically: true, encoding: .utf8)
        dirty = false
    }
}


enum DYLaunchMute {
    static let key = "douyin_launch_muted_v1"
    static let mutedKey = "douyin_muted_v1"
    nonisolated(unsafe) private static var lastMuted: Bool?
    nonisolated(unsafe) private static var observer: NSObjectProtocol?


    static var sessionOptions: AVAudioSession.CategoryOptions {
        UserDefaults.standard.bool(forKey: mutedKey) ? [.mixWithOthers] : []
    }

    static func apply() {
        if UserDefaults.standard.bool(forKey: key) { UserDefaults.standard.set(true, forKey: mutedKey) }
        lastMuted = UserDefaults.standard.bool(forKey: mutedKey)

        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            let now = UserDefaults.standard.bool(forKey: mutedKey)
            guard now != lastMuted else { return }
            lastMuted = now
            let s = AVAudioSession.sharedInstance()
            try? s.setCategory(.playback, mode: .moviePlayback, options: sessionOptions)
            if !now { try? s.setActive(true) }
        }
    }
}
