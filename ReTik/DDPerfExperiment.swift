import Foundation


enum DDPerfExperiment {
    static func off(_ name: String) -> Bool {
        #if DEBUG
        return (ProcessInfo.processInfo.environment["RETIK_PERF_OFF"] ?? "").split(separator: ",").contains(Substring(name))
        #else
        return false
        #endif
    }
}
