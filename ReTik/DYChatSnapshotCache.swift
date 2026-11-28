import SwiftUI
import UIKit
import WebKit
import CryptoKit






@MainActor
final class DYChatSnapshotCache {
    static let shared = DYChatSnapshotCache()

    struct Key: Hashable {
        let scope: String
        let chatID: String
        let width: Int
        let height: Int
        let dark: Bool
        var file: String {
            let raw = "\(scope)|\(chatID)|\(width)x\(height)|\(dark ? "d" : "l")"
            return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32) + ".jpg"
        }
    }

    private let memory = NSCache<NSString, UIImage>()
    private let dir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("chat-snapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private let io = DispatchQueue(label: "retik.chat-snapshot.io", qos: .utility)

    private init() {
        memory.countLimit = 40
    }

    func key(scope: String, chatID: String, size: CGSize, dark: Bool) -> Key? {
        guard !scope.isEmpty, !chatID.isEmpty, size.width > 10, size.height > 10 else { return nil }
        return Key(scope: scope, chatID: chatID, width: Int(size.width.rounded()), height: Int(size.height.rounded()), dark: dark)
    }


    func image(for key: Key) -> UIImage? {
        if let hit = memory.object(forKey: key.file as NSString) { return hit }
        let url = dir.appendingPathComponent(key.file)
        guard let data = try? Data(contentsOf: url), let img = UIImage(data: data, scale: UIScreen.main.scale) else { return nil }
        memory.setObject(img, forKey: key.file as NSString)
        return img
    }


    func capture(_ web: WKWebView, key: Key) async {
        guard web.bounds.width > 10, web.bounds.height > 10 else { return }
        let t0 = Date()
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        let img: UIImage? = await withCheckedContinuation { cont in
            web.takeSnapshot(with: config) { image, _ in cont.resume(returning: image) }
        }
        guard let img else { return }
        memory.setObject(img, forKey: key.file as NSString)
        let url = dir.appendingPathComponent(key.file)
        let d = dir
        io.async {
            if let data = img.jpegData(compressionQuality: 0.82) { try? data.write(to: url, options: .atomic) }

            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey]),
                  files.count > 80 else { return }
            let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            for (f, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(80) { try? fm.removeItem(at: f) }
        }
        DYLiveModel.log("DDCHAT_SNAP save id=\(key.chatID.suffix(6)) ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
    }


    func clear() async -> Bool {
        memory.removeAllObjects()
        let directory = dir
        return await withCheckedContinuation { continuation in
            io.async { continuation.resume(returning: DYStorageFiles.resetCacheDirectory(directory)) }
        }
    }


    func clearAll() {
        memory.removeAllObjects()
        let d = dir
        io.async {
            try? FileManager.default.removeItem(at: d)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }
}
