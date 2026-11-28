

import Foundation


struct DYCommentUnconfirmed: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}


struct DYPendingSend {
    enum State: Equatable {
        case sending

        case failed(String)

        case unknown(String)
    }
    static let prefix = "local-"
    static func isLocal(_ id: String) -> Bool { id.hasPrefix(prefix) }

    let text: String
    var imageDraft: DYCommentImageDraft?
    var uploaded: DYImageXUploadResult?

    let top: String?
    let replyTo: String?

    let replyTarget: DYComment?
    let sentAt: Double
    var state: State = .sending
}


enum DYCommentDraftStore {
    static let key = "douyin_comment_drafts_v1"
    static let maxAge: TimeInterval = 3 * 86_400
    static let capacity = 50
    struct Entry: Codable, Equatable { var text: String; var at: Date }

    static func id(_ aweme: String, top: String?, to: String?) -> String {
        [aweme, top ?? "0", to ?? "0"].joined(separator: ":")
    }

    static func load(_ id: String, now: Date = Date(), defaults: UserDefaults = .standard) -> String? {
        guard let e = read(defaults)[id], now.timeIntervalSince(e.at) <= maxAge,
              !e.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return e.text
    }

    static func save(_ id: String, text: String, now: Date = Date(), defaults: UserDefaults = .standard) {
        var all = read(defaults).filter { now.timeIntervalSince($0.value.at) <= maxAge }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { all[id] = nil }
        else { all[id] = Entry(text: text, at: now) }
        if all.count > capacity {
            for k in all.sorted(by: { $0.value.at < $1.value.at }).prefix(all.count - capacity).map(\.key) { all[k] = nil }
        }
        if let d = try? JSONEncoder().encode(all) { defaults.set(d, forKey: key) }
    }

    static func remove(_ id: String, defaults: UserDefaults = .standard) { save(id, text: "", defaults: defaults) }

    private static func read(_ defaults: UserDefaults) -> [String: Entry] {
        guard let d = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: d)) ?? [:]
    }
}
