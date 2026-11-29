import AVFoundation
import UIKit





@MainActor
enum DYFirstFrame {
    private static let mem: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private static var pending: Set<String> = []

    private static let queue = DispatchQueue(label: "retik.firstframe", qos: .utility, attributes: .concurrent)

    static func cached(_ id: String) -> UIImage? { mem.object(forKey: id as NSString) }


    static func prefetch(_ items: [DYAweme], from index: Int, ahead: Int = 3) {
        guard items.indices.contains(index) else { return }
        let window = items[index...].prefix(ahead + 1)
        for a in window {
            guard a.images.isEmpty, let s = a.play, let remote = URL(string: s) else { continue }
            if cached(a.id) != nil || pending.contains(a.id) { continue }
            let local = DYVideoCache.localURL(a.id)
            if DYStream.enabled, local == nil { continue }
            pending.insert(a.id)
            let url = local ?? remote
            let id = a.id
            queue.async {
                let generated = decode(url)
                DispatchQueue.main.async {
                    pending.remove(id)
                    if let generated {
                        let cost = generated.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
                        mem.setObject(generated, forKey: id as NSString, cost: cost)
                    }
                }
            }
        }
    }

    private static func decode(_ url: URL) -> UIImage? {
        let asset = url.isFileURL ? AVURLAsset(url: url) : DYMedia.asset(url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 720, height: 1280)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 1.0, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 1.0, preferredTimescale: 600)
        if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) {
            return UIImage(cgImage: cg)
        }
        return nil
    }
}
