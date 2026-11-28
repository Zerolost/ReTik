import Foundation




final class DYReadiness {
    private static let lock = NSLock()
    private static var ready = Set<String>()

    static func mark(_ id: String) {
        lock.lock(); ready.insert(id); lock.unlock()
    }

    static func clear(_ id: String) {
        lock.lock(); ready.remove(id); lock.unlock()
    }

    static func isReady(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ready.contains(id)
    }

    static func reset() {
        lock.lock(); ready.removeAll(); lock.unlock()
    }
}
