import AVFoundation
import Foundation
import Network
#if canImport(UIKit)
import UIKit
#endif











enum DYStream {
    static let scheme = "ddstream"


    static let enabled = true

    static let saverOn = true

    static let wifiSaverOn = true

    static var saving: Bool { saverOn && DYNetPath.shared.cellular }

    static func url(for id: String) -> URL { URL(string: "\(scheme)://v/\(id)")! }


    static func peekURL(for id: String) -> URL { URL(string: "\(scheme)://v/\(id)?peek=1")! }
    static func id(of url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        let id = url.lastPathComponent
        return id.isEmpty ? nil : id
    }
    static func isPeek(_ url: URL) -> Bool { url.query?.contains("peek=1") == true }


    static func peekAsset(for playing: AVURLAsset) -> AVURLAsset {
        guard let key = id(of: playing.url) else { return playing }
        let a = AVURLAsset(url: peekURL(for: key))
        a.resourceLoader.setDelegate(DYStreamLoader.shared, queue: DYStreamLoader.queue)
        return a
    }


    static func asset(for item: DYAweme, remote: URL) -> AVURLAsset {
        if remote.isFileURL { return AVURLAsset(url: remote) }
        if let local = DYVideoCache.localURL(item.id) { return AVURLAsset(url: local) }
        guard enabled else { return DYMedia.asset(remote) }
        let key = DYStreamStore.shared.register(item, remote: remote)
        let asset = AVURLAsset(url: url(for: key))
        asset.resourceLoader.setDelegate(DYStreamLoader.shared, queue: DYStreamLoader.queue)
        return asset
    }


    static func reuseAsset(id: String) -> AVURLAsset? {
        guard enabled, let item = DYStreamStore.shared.item(id), let remote = item.play.flatMap(URL.init(string:)) else { return nil }
        let a = asset(for: item, remote: remote)
        return a.url.isFileURL || a.url.scheme == scheme ? a : nil
    }


    static func asset(id: String, remote: URL) -> AVURLAsset {
        guard enabled, !remote.isFileURL, let item = DYStreamStore.shared.item(id) else {
            return remote.isFileURL ? AVURLAsset(url: remote) : DYMedia.asset(remote)
        }
        return asset(for: item, remote: remote)
    }
}






enum DYNetPolicy {
    struct Plan: Equatable {
        let lowQuality: Bool

        let preload: Int

        let whole: Int
    }

    nonisolated static func plan(cellular: Bool, wifiSaver: Bool, cellSaver: Bool, streaming: Bool, limit: Int) -> Plan {
        let n = min(max(limit, 1), 10)

        guard streaming else { return Plan(lowQuality: false, preload: n, whole: n) }
        if cellular {
            return cellSaver ? Plan(lowQuality: true, preload: 1, whole: 0) : Plan(lowQuality: false, preload: 2, whole: 2)
        }
        return Plan(lowQuality: false, preload: n, whole: wifiSaver ? 0 : n)
    }

    static var current: Plan {
        plan(cellular: DYNetPath.shared.cellular, wifiSaver: DYStream.wifiSaverOn, cellSaver: DYStream.saverOn,
             streaming: DYStream.enabled, limit: DYVideoCache.limit)
    }
}


final class DYNetPath: @unchecked Sendable {
    static let shared = DYNetPath()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var _cellular = false
    var cellular: Bool { lock.lock(); defer { lock.unlock() }; return _cellular }

    private init() {
        #if DEBUG

        if ProcessInfo.processInfo.environment["RETIK_FORCE_CELLULAR"] == "1" { _cellular = true; return }
        #endif
        monitor.pathUpdateHandler = { [weak self] path in
            let cell = path.status == .satisfied && (path.isExpensive || path.usesInterfaceType(.cellular))
            self?.lock.lock(); self?._cellular = cell; self?.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "retik.netpath"))
    }
}




final class DYStreamEntry: @unchecked Sendable {

    let id: String

    let key: String
    var item: DYAweme

    var sources: [URL]
    var source: URL?

    var resolved: URL?
    var total: Int64?
    var contentType = "video/mp4"
    var ranges: [Range<Int64>] = []
    var mediaStart: Int64?

    var windows: [Range<Int64>] = []

    var fetched: Int64 = 0
    var lastUsed = Date()
    var adopted = false

    var pumping = false

    var inflight: [Range<Int64>] = []

    var infoTask: Task<Void, Error>?
    let lock = NSLock()

    init(key: String, item: DYAweme, sources: [URL]) {
        id = item.id; self.key = key; self.item = item; self.sources = sources
    }

    var dataURL: URL { DYStreamStore.dir.appendingPathComponent("\(key).part") }
    var metaURL: URL { DYStreamStore.dir.appendingPathComponent("\(key).json") }

    struct Meta: Codable { var total: Int64; var contentType: String; var ranges: [[Int64]]; var mediaStart: Int64? }

    func loadMeta() {
        guard let d = try? Data(contentsOf: metaURL), let m = try? JSONDecoder().decode(Meta.self, from: d),
              FileManager.default.fileExists(atPath: dataURL.path) else { return }
        guard m.total > 0,
              let size = (try? FileManager.default.attributesOfItem(atPath: dataURL.path)[.size]) as? NSNumber else { return }
        total = m.total; contentType = m.contentType
        mediaStart = m.mediaStart.flatMap { $0 >= 0 && $0 <= m.total ? $0 : nil }
        ranges = m.ranges.reduce(into: []) { result, r in
            guard r.count == 2, r[0] >= 0, r[0] < r[1], r[1] <= min(m.total, size.int64Value) else { return }
            result = DYStreamPlan.insert(r[0]..<r[1], into: result)
        }
    }

    func saveMeta() {
        guard let total else { return }
        let m = Meta(total: total, contentType: contentType, ranges: ranges.map { [$0.lowerBound, $0.upperBound] }, mediaStart: mediaStart)
        if let d = try? JSONEncoder().encode(m) { try? d.write(to: metaURL, options: .atomic) }
    }

    func read(_ offset: Int64, _ count: Int) -> Data? {
        guard count > 0, DYStreamPlan.contiguous(from: offset, in: ranges) >= Int64(count),
              let h = try? FileHandle(forReadingFrom: dataURL) else { return nil }
        defer { try? h.close() }
        try? h.seek(toOffset: UInt64(offset))
        return try? h.read(upToCount: count)
    }

    func write(_ data: Data, at offset: Int64) throws {
        guard offset >= 0, !data.isEmpty, Int64(data.count) <= Int64.max - offset else { throw URLError(.badServerResponse) }
        let fm = FileManager.default
        if !fm.fileExists(atPath: dataURL.path) { fm.createFile(atPath: dataURL.path, contents: nil) }
        let h = try FileHandle(forWritingTo: dataURL)
        defer { try? h.close() }
        try h.seek(toOffset: UInt64(offset))
        try h.write(contentsOf: data)
        ranges = DYStreamPlan.insert(offset..<(offset + Int64(data.count)), into: ranges)
        fetched += Int64(data.count)
        if mediaStart == nil, let total {
            mediaStart = DYStreamPlan.mediaStart(total: total) { o, n in
                let have = DYStreamPlan.contiguous(from: o, in: ranges)
                return have >= 8 ? self.readRaw(o, Int(min(Int64(n), have))) : nil
            }
        }
    }

    private func readRaw(_ offset: Int64, _ count: Int) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: dataURL) else { return nil }
        defer { try? h.close() }
        try? h.seek(toOffset: UInt64(offset))
        return try? h.read(upToCount: count)
    }

    var shape: DYStreamPlan.Shape? {
        guard let total else { return nil }
        return .init(total: total, mediaStart: mediaStart ?? 0, duration: item.duration)
    }

    var complete: Bool { total.map { DYStreamPlan.isComplete(ranges, total: $0) } ?? false }
}


final class DYStreamStore: @unchecked Sendable {
    static let shared = DYStreamStore()
    static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dd-videos", isDirectory: true).appendingPathComponent("stream", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static let keep = 12

    private let lock = NSLock()
    private var entries: [String: DYStreamEntry] = [:]
    private var items: [String: DYAweme] = [:]
    private var currentID: String?
    private var playhead: [String: Double] = [:]

    private var advancedAt = Date.distantPast

    private(set) var sessionBytes: Int64 = 0


    @discardableResult
    func register(_ item: DYAweme, remote: URL) -> String {
        let saver = DYStream.saving ? item.playSaver.flatMap(URL.init(string:)) : nil
        let key = saver != nil ? item.id + "~s" : item.id
        var sources = [saver, remote, item.play.flatMap(URL.init(string:)), item.playAlt.flatMap(URL.init(string:))].compactMap { $0 }
        var seen = Set<URL>(); sources = sources.filter { seen.insert($0).inserted }
        lock.lock(); defer { lock.unlock() }
        items[item.id] = item
        if let e = entries[key] { e.item = item; e.sources = sources; e.lastUsed = Date(); return key }
        let e = DYStreamEntry(key: key, item: item, sources: sources)
        e.loadMeta()
        entries[key] = e
        return key
    }

    func item(_ id: String) -> DYAweme? { lock.lock(); defer { lock.unlock() }; return items[id] }

    func entry(_ key: String) -> DYStreamEntry? {
        lock.lock(); defer { lock.unlock() }
        let e = entries[key]; e?.lastUsed = Date(); return e
    }


    func setPlayhead(_ id: String, _ seconds: Double) {
        lock.lock()
        let previous = currentID
        let moved = previous != id || abs((playhead[id] ?? -1) - seconds) > 0.05
        currentID = id; playhead[id] = seconds
        if moved { advancedAt = Date() }
        let leaving = previous != id ? entries.values.filter { $0.id == previous } : []
        lock.unlock()
        DYStreamLoader.shared.bump()
        logLeave(leaving)
        if previous != id, let e = entry(forVideo: id) { DYStreamLoader.shared.pump(e) }
        if previous != id { scheduleTrim() }
    }



    func activate(_ id: String, at seconds: Double = 0) {
        lock.lock()
        let previous = currentID
        let changed = previous != id

        let unmet = changed ? ttfbArmed : nil
        if changed { currentID = id; advancedAt = Date(); if playhead[id] == nil { playhead[id] = seconds }; ttfbArmed = (id, Date()) }
        let leaving = changed ? entries.values.filter { $0.id == previous } : []
        lock.unlock()
        if let unmet { DYLiveModel.log("DDTTFB \(unmet.id.suffix(6)) ms=-1 src=buffered") }
        if changed { DYStreamLoader.shared.bump(); scheduleTrim() }
        logLeave(leaving)
        if let e = entry(forVideo: id) { DYStreamLoader.shared.pump(e) }
    }


    private var ttfbArmed: (id: String, at: Date)?
    func noteFirstByte(_ id: String, src: String) {
        lock.lock()
        guard let a = ttfbArmed, a.id == id else { lock.unlock(); return }
        ttfbArmed = nil
        lock.unlock()
        DYLiveModel.log("DDTTFB \(id.suffix(6)) ms=\(Int(Date().timeIntervalSince(a.at) * 1000)) src=\(src)")
    }

    private var trimScheduled = false

    func scheduleTrim() {
        lock.lock(); let skip = trimScheduled; trimScheduled = true; lock.unlock()
        guard !skip else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.trimScheduled = false; self.lock.unlock()
            self.trim()
        }
    }


    private func logLeave(_ list: [DYStreamEntry]) {
        for e in list {
            e.lock.lock(); let got = e.fetched, total = e.total ?? 0, have = DYStreamPlan.covered(e.ranges); e.lock.unlock()
            DYLiveModel.log("DDSTREAM leave \(e.id.suffix(6)) key=\(e.key == e.id ? "hd" : "saver") net=\(got / 1024)KB have=\(have / 1024)KB total=\(total / 1024)KB watched=\(Int(position(e.id) ?? 0))/\(Int(e.item.duration))s session=\(sessionBytes / 1024 / 1024)MB")
        }
    }


    func isStarving(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }


        return currentID == id && Date().timeIntervalSince(advancedAt) > 1.5
    }


    func entry(forVideo id: String) -> DYStreamEntry? {
        lock.lock(); defer { lock.unlock() }
        return entries.values.filter { $0.id == id }.max { $0.lastUsed < $1.lastUsed }
    }

    func isCurrent(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return currentID == id }


    func debugLine(forVideo id: String) -> String {
        guard let e = entry(forVideo: id) else { return "stream=none" }
        let horizon = self.horizon(e).map { "\($0 / 1024)KB" } ?? "-"
        let starving = isStarving(id)
        e.lock.lock(); defer { e.lock.unlock() }
        func kb(_ r: Range<Int64>) -> String { "\(r.lowerBound / 1024)-\(r.upperBound / 1024)" }
        let total = e.total.map { "\($0 / 1024)KB" } ?? "?"
        return "key=\(e.key == e.id ? "hd" : "saver") total=\(total) moovEnd=\(e.mediaStart.map { "\($0 / 1024)KB" } ?? "?") have=[\(e.ranges.map(kb).joined(separator: ","))] inflight=[\(e.inflight.map(kb).joined(separator: ","))] horizon=\(horizon) starving=\(starving) pumping=\(e.pumping) windows=\(e.windows.count)"
    }
    func position(_ id: String) -> Double? { lock.lock(); defer { lock.unlock() }; return playhead[id] }

    func noteFetched(_ n: Int64) { lock.lock(); sessionBytes += n; lock.unlock() }


    func horizon(_ e: DYStreamEntry) -> Int64? {
        e.lock.lock(); let shape = e.shape; e.lock.unlock()
        guard let shape else { return nil }
        return DYStreamPlan.horizon(shape: shape, playhead: position(e.id), current: isCurrent(e.id),
                                    cellular: DYNetPath.shared.cellular)
    }


    func finishIfComplete(_ e: DYStreamEntry) {
        e.lock.lock(); let done = e.complete && !e.adopted, total = e.total ?? 0
        if done { e.adopted = true }
        e.lock.unlock()
        guard done else { return }
        let item = e.item, src = e.dataURL
        Task { await DYVideoCache.shared.adoptStreamed(item, file: src, bytes: Int(total)) }
        DYLiveModel.log("DDSTREAM complete \(e.id.suffix(6)) \(total / 1024)KB")
    }


    static let keepBytes: Int64 = 192 * 1024 * 1024
    static let entryByteLimit: Int64 = 32 * 1024 * 1024

    private let diskLock = NSLock()

    private func fits(_ range: Range<Int64>, entry e: DYStreamEntry) -> Bool {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: [.fileAllocatedSizeKey, .fileSizeKey]) else { return false }
        var bytes: Int64 = 0
        for file in files {
            guard let values = try? file.resourceValues(forKeys: [.fileAllocatedSizeKey, .fileSizeKey]),
                  let size = values.fileAllocatedSize ?? values.fileSize, size >= 0,
                  Int64(size) <= Self.keepBytes - bytes else { return false }
            bytes += Int64(size)
        }
        return DYStreamPlan.fitsCache(range, cached: e.ranges, entryLimit: Self.entryByteLimit,
                                      diskBytes: bytes, diskLimit: Self.keepBytes)
    }

    func canCache(_ e: DYStreamEntry, range: Range<Int64>) -> Bool {
        diskLock.lock(); defer { diskLock.unlock() }
        lock.lock(); let registered = entries[e.key] === e; lock.unlock()
        guard registered else { return false }
        e.lock.lock(); defer { e.lock.unlock() }
        return fits(range, entry: e)
    }

    func store(_ data: Data, at offset: Int64, entry e: DYStreamEntry) -> Bool {
        diskLock.lock(); defer { diskLock.unlock() }
        lock.lock(); let registered = entries[e.key] === e; lock.unlock()
        guard registered else { return false }
        e.lock.lock(); defer { e.lock.unlock() }
        let range = offset..<(offset + Int64(data.count))
        guard fits(range, entry: e) else { return false }
        do {
            try e.write(data, at: offset)
            e.saveMeta()
            return true
        } catch { return false }
    }




    func trim() {
        diskLock.lock(); defer { diskLock.unlock() }
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let files = try? fm.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: keys) else { return }
        lock.lock()
        let current = currentID
        let busy = Set(entries.values.filter { e in
            e.lock.lock(); defer { e.lock.unlock() }
            return !e.inflight.isEmpty || e.pumping || e.id == current
        }.map(\.key))
        lock.unlock()
        let names = Set(files.map(\.lastPathComponent))
        let now = Date()
        func mtime(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        func size(_ u: URL) -> Int64 {
            let v = try? u.resourceValues(forKeys: [.fileAllocatedSizeKey, .fileSizeKey])
            return Int64(v?.fileAllocatedSize ?? v?.fileSize ?? 0)
        }
        func untouchable(_ key: String, _ u: URL) -> Bool { busy.contains(key) || now.timeIntervalSince(mtime(u)) < 120 }
        var removed = 0, freed: Int64 = 0
        func drop(_ key: String) {
            let part = Self.dir.appendingPathComponent(key + ".part"), meta = Self.dir.appendingPathComponent(key + ".json")
            freed += size(part)
            try? fm.removeItem(at: part); try? fm.removeItem(at: meta)
            lock.lock(); entries[key] = nil; lock.unlock()
            removed += 1
        }

        for f in files where f.pathExtension == "json" && !names.contains(f.deletingPathExtension().lastPathComponent + ".part") {
            try? fm.removeItem(at: f)
        }
        var parts = files.filter { $0.pathExtension == "part" }

        for f in parts {
            let key = f.deletingPathExtension().lastPathComponent
            let id = String(key.split(separator: "~").first ?? Substring(key))
            let orphan = !names.contains(key + ".json")
            if (DYVideoCache.localURL(id) != nil || orphan) && !untouchable(key, f) { drop(key) }
        }
        parts = parts.filter { fm.fileExists(atPath: $0.path) }.sorted { mtime($0) > mtime($1) }
        var kept = 0, keptBytes: Int64 = 0
        for f in parts {
            let key = f.deletingPathExtension().lastPathComponent
            let b = size(f)
            if untouchable(key, f) || (kept < Self.keep && keptBytes + b <= Self.keepBytes) {
                kept += 1; keptBytes += b
            } else {
                drop(key)
            }
        }
        if removed > 0 {
            DYLiveModel.log("DDSTREAM trim removed=\(removed) freed=\(freed / 1024 / 1024)MB kept=\(kept) keptMB=\(keptBytes / 1024 / 1024)")
        }
    }


    func dropPartial(_ id: String) {
        diskLock.lock(); defer { diskLock.unlock() }
        lock.lock()
        let parts = entries.values.filter { $0.id == id && !$0.adopted }
        lock.unlock()
        lock.lock(); let current = currentID; lock.unlock()
        for e in parts {

            e.lock.lock(); let busy = !e.inflight.isEmpty || e.pumping || e.id == current; e.lock.unlock()
            if busy { continue }

            try? FileManager.default.removeItem(at: e.metaURL)
            try? FileManager.default.removeItem(at: e.dataURL)
            lock.lock(); entries[e.key] = nil; lock.unlock()
        }
    }

    func clearAll() {
        diskLock.lock(); defer { diskLock.unlock() }
        lock.lock(); entries = [:]; lock.unlock()
        try? FileManager.default.removeItem(at: Self.dir)
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
    }
}





final class DYStreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let shared = DYStreamLoader()
    static let queue = DispatchQueue(label: "retik.stream.loader")

    private static func makeSession() -> URLSession {
        let c = URLSessionConfiguration.default
        c.httpMaximumConnectionsPerHost = 6
        c.timeoutIntervalForRequest = 20
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }
    private var _session = DYStreamLoader.makeSession()
    private var session: URLSession { lock.lock(); defer { lock.unlock() }; return _session }

    private var live: [ObjectIdentifier: DYChunkStream] = [:]
    private var backgroundAt: Date?
    private var lifecycle: [NSObjectProtocol] = []

    override init() {
        super.init()
        #if canImport(UIKit)
        let nc = NotificationCenter.default
        lifecycle = [
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
                self?.lock.lock(); self?.backgroundAt = Date(); self?.lock.unlock()
            },
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
                self?.reviveAfterForeground()
            },
        ]
        #endif
    }

    private func track(_ c: DYChunkStream) { lock.lock(); live[ObjectIdentifier(c)] = c; lock.unlock() }
    private func untrack(_ id: ObjectIdentifier) { lock.lock(); live[id] = nil; lock.unlock() }




    private func reviveAfterForeground() {
        lock.lock()
        let away = backgroundAt.map { Date().timeIntervalSince($0) } ?? 0
        backgroundAt = nil
        guard away >= DYStreamPlan.reviveAfterBackground else { lock.unlock(); return }
        let old = _session
        _session = DYStreamLoader.makeSession()
        let streams = Array(live.values)
        live.removeAll()
        lock.unlock()
        streams.forEach { $0.abortForRevive() }
        old.finishTasksAndInvalidate()
        DYLiveModel.log("DDSTREAM revive away=\(Int(away))s aborted=\(streams.count)")
    }

    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    private var generation = 0

    func bump() { lock.lock(); generation &+= 1; lock.unlock() }
    private var gen: Int { lock.lock(); defer { lock.unlock() }; return generation }


    private func park(seconds: Double) async throws {
        let start = gen
        let deadline = Date().addingTimeInterval(seconds)
        while gen == start, Date() < deadline {
            try await Task.sleep(for: .milliseconds(150))
        }
    }




    func pump(_ e: DYStreamEntry) {
        e.lock.lock()
        if e.pumping { e.lock.unlock(); return }
        e.pumping = true
        e.lock.unlock()
        Task.detached(priority: .utility) { [weak self] in
            defer { e.lock.lock(); e.pumping = false; e.lock.unlock() }
            guard let self else { return }
            if DYVideoCache.localURL(e.id) != nil { return }
            do { try await self.ensureInfo(e, cacheOnly: true) } catch { return }
            while DYStreamStore.shared.isCurrent(e.id), !Task.isCancelled, DYVideoCache.localURL(e.id) == nil {
                let horizon = DYStreamStore.shared.horizon(e) ?? 0
                let pos = DYStreamStore.shared.position(e.id) ?? 0
                e.lock.lock()
                guard let total = e.total, let shape = e.shape else { e.lock.unlock(); return }

                var need = shape.offset(at: pos)
                if pos < 1 { need = 0 }
                need += DYStreamPlan.contiguous(from: need, in: e.ranges)



                let playOffset = pos < 1 ? 0 : shape.offset(at: pos)
                let ahead = need - playOffset, window = max(horizon - playOffset, 1)
                var fetch: Range<Int64>? = nil
                if need < total, ahead < window / 2 || horizon - need >= DYStreamPlan.minFetchBytes {
                    var end = min(total, max(horizon, need + DYStreamPlan.minFetchBytes), need + DYStreamPlan.chunkBytes)
                    if let next = DYStreamPlan.nextCachedStart(after: need, in: e.ranges) { end = min(end, next) }
                    if end > need { fetch = need..<end }
                }
                if let f = fetch, e.inflight.contains(where: { $0.overlaps(f) }) { fetch = nil }
                if let f = fetch { e.inflight.append(f) }
                e.lock.unlock()
                guard let fetch else {
                    if need >= total { return }
                    try? await self.park(seconds: 2)
                    continue
                }
                do { try await self.download(e, fetch, cacheOnly: true, sink: nil) } catch {
                    e.lock.lock(); e.inflight.removeAll { $0 == fetch }; e.lock.unlock()
                    if error is DownloadError { return }
                    if !DYChunkStream.isRevive(error) { try? await Task.sleep(for: .seconds(1)) }
                    continue
                }
                e.lock.lock(); e.inflight.removeAll { $0 == fetch }; e.lock.unlock()
            }
        }
    }



    func fillWhole(_ item: DYAweme, remote: URL) async -> Bool {
        let key = DYStreamStore.shared.register(item, remote: remote)
        guard let e = DYStreamStore.shared.entry(key) else { return false }
        do { try await ensureInfo(e, cacheOnly: true) } catch { return false }
        while !Task.isCancelled {
            e.lock.lock()
            guard let total = e.total else { e.lock.unlock(); return false }
            if e.complete { e.lock.unlock(); return true }

            let need: Int64 = (e.ranges.first?.lowerBound ?? 1) > 0 ? 0 : (e.ranges.first?.upperBound ?? 0)
            var end = min(total, need + DYStreamPlan.chunkBytes)
            if let next = DYStreamPlan.nextCachedStart(after: need, in: e.ranges) { end = min(end, next) }
            let busy = e.inflight.contains { $0.contains(need) }
            let fetch = need..<end
            if !busy { e.inflight.append(fetch) }
            e.lock.unlock()
            if busy { try? await Task.sleep(for: .milliseconds(200)); continue }
            defer { e.lock.lock(); e.inflight.removeAll { $0 == fetch }; e.lock.unlock() }
            do { try await download(e, fetch, cacheOnly: true, sink: nil) } catch { return false }
        }
        return false
    }



    func fillHead(_ item: DYAweme, remote: URL) async {
        let key = DYStreamStore.shared.register(item, remote: remote)
        guard let e = DYStreamStore.shared.entry(key) else { return }
        do { try await ensureInfo(e, cacheOnly: true) } catch { return }
        while !Task.isCancelled {

            guard let horizon = DYStreamStore.shared.horizon(e) else { return }
            e.lock.lock()
            guard let total = e.total else { e.lock.unlock(); return }
            let limit = min(total, horizon)
            let need = DYStreamPlan.contiguous(from: 0, in: e.ranges)
            if need >= limit { e.lock.unlock(); return }
            var end = min(limit, need + DYStreamPlan.chunkBytes)
            if let next = DYStreamPlan.nextCachedStart(after: need, in: e.ranges) { end = min(end, next) }
            let fetch = need..<end
            let busy = e.inflight.contains { $0.overlaps(fetch) }
            if !busy { e.inflight.append(fetch) }
            e.lock.unlock()

            if busy { try? await Task.sleep(for: .milliseconds(150)); continue }
            defer { e.lock.lock(); e.inflight.removeAll { $0 == fetch }; e.lock.unlock() }
            do { try await download(e, fetch, cacheOnly: true, sink: nil) } catch { return }
        }
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource req: AVAssetResourceLoadingRequest) -> Bool {
        guard let url = req.request.url, let streamKey = DYStream.id(of: url), let e = DYStreamStore.shared.entry(streamKey) else { return false }
        if DYStream.isPeek(url) { servePeek(req, entry: e); return true }
        let key = ObjectIdentifier(req)
        let t = Task { [weak self] in
            await self?.serve(req, entry: e)
            self?.lock.lock(); self?.tasks[key] = nil; self?.lock.unlock()
        }
        lock.lock(); tasks[key] = t; lock.unlock()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel req: AVAssetResourceLoadingRequest) {
        lock.lock(); let t = tasks.removeValue(forKey: ObjectIdentifier(req)); lock.unlock()
        t?.cancel()
    }




    private func servePeek(_ req: AVAssetResourceLoadingRequest, entry e: DYStreamEntry) {
        e.lock.lock(); let total = e.total; e.lock.unlock()
        guard let total else { DDSeekProbe.peek(miss: true); req.finishLoading(with: URLError(.resourceUnavailable)); return }
        if let info = req.contentInformationRequest {
            info.contentType = "public.mpeg-4"
            info.contentLength = total
            info.isByteRangeAccessSupported = true
        }
        guard let dr = req.dataRequest else { req.finishLoading(); return }
        let want: Int64 = dr.requestsAllDataToEndOfResource ? total - dr.requestedOffset : Int64(dr.requestedLength)
        let end = min(total, dr.requestedOffset + want)
        var cursor = max(dr.requestedOffset, dr.currentOffset)
        let whole = DYVideoCache.localURL(e.id).flatMap { try? FileHandle(forReadingFrom: $0) }
        defer { try? whole?.close() }
        while cursor < end {
            if req.isCancelled { return }
            var d: Data?
            if let whole {
                try? whole.seek(toOffset: UInt64(cursor))
                d = try? whole.read(upToCount: Int(min(end - cursor, 2 * 1024 * 1024)))
            } else {
                e.lock.lock()
                let local = DYStreamPlan.contiguous(from: cursor, in: e.ranges)
                if local > 0 { d = e.read(cursor, Int(min(local, end - cursor, 2 * 1024 * 1024))) }
                e.lock.unlock()
            }
            guard let d, !d.isEmpty else {
                DDSeekProbe.peek(miss: true)
                req.finishLoading(with: URLError(.resourceUnavailable)); return
            }
            dr.respond(with: d); cursor += Int64(d.count)
        }
        DDSeekProbe.peek(miss: false)
        req.finishLoading()
    }

    private func serve(_ req: AVAssetResourceLoadingRequest, entry e: DYStreamEntry) async {
        do {
            try await ensureInfo(e)
            guard let total = e.total else { throw URLError(.badServerResponse) }
            if let info = req.contentInformationRequest {
                info.contentType = "public.mpeg-4"
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            guard let dr = req.dataRequest else { req.finishLoading(); return }
            let start = dr.requestedOffset
            let want: Int64 = dr.requestsAllDataToEndOfResource ? total - start : Int64(dr.requestedLength)
            let end = min(total, start + want)
            var cursor = max(start, dr.currentOffset)
            var revives = 0
            var waitInflightSince: Date?
            var parks = 0
            #if DEBUG
            let reqT0 = Date(), reqStart = cursor
            if DYStreamStore.shared.isCurrent(e.id) {
                DYLiveModel.log("DDSTREAMREQ \(e.id.suffix(6)) open at=\(cursor / 1024)KB want=\(want / 1024)KB toEnd=\(dr.requestsAllDataToEndOfResource) pos=\(String(format: "%.1f", DYStreamStore.shared.position(e.id) ?? -1))")
            }
            defer {
                if DYStreamStore.shared.isCurrent(e.id) {
                    DYLiveModel.log("DDSTREAMREQ \(e.id.suffix(6)) close at=\(reqStart / 1024)KB served=\((cursor - reqStart) / 1024)KB in=\(Int(Date().timeIntervalSince(reqT0) * 1000))ms cancelled=\(Task.isCancelled)")
                }
            }
            #endif


            e.lock.lock(); let shape = e.shape; e.lock.unlock()
            if let h = DYStreamStore.shared.horizon(e), let shape, cursor > h + DYStreamPlan.jumpSlack,
               DYStreamStore.shared.isCurrent(e.id) || cursor > shape.total * 9 / 10 {
                e.lock.lock(); e.windows = Array((e.windows + [DYStreamPlan.jumpWindow(from: cursor, shape: shape)]).suffix(4)); e.lock.unlock()
                DDSeekProbe.jump(e.id, at: cursor, shape: shape)
            }

            if let whole = DYVideoCache.localURL(e.id), let h = try? FileHandle(forReadingFrom: whole) {
                defer { try? h.close() }
                let size = Int64((try? whole.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                if size == total {
                    try? h.seek(toOffset: UInt64(cursor))
                    while cursor < end {
                        try Task.checkCancellation()
                        guard let d = try h.read(upToCount: Int(min(end - cursor, 2 * 1024 * 1024))), !d.isEmpty else { break }
                        dr.respond(with: d); cursor += Int64(d.count)
                    }
                    if cursor >= end { DYStreamStore.shared.noteFirstByte(e.id, src: "file"); req.finishLoading(); return }
                }
            }
            while cursor < end {
                try Task.checkCancellation()

                e.lock.lock()
                let local = DYStreamPlan.contiguous(from: cursor, in: e.ranges)
                e.lock.unlock()
                if local > 0 {
                    let n = Int(min(local, end - cursor, 2 * 1024 * 1024))
                    e.lock.lock(); let d = e.read(cursor, n); e.lock.unlock()
                    guard let d, !d.isEmpty else { throw URLError(.cannotOpenFile) }
                    dr.respond(with: d)
                    DYStreamStore.shared.noteFirstByte(e.id, src: "local")
                    cursor += Int64(d.count)
                    continue
                }


                let horizon = DYStreamStore.shared.horizon(e) ?? total
                let starving = DYStreamStore.shared.isStarving(e.id)
                e.lock.lock()
                if e.inflight.contains(where: { $0.contains(cursor) }) {
                    e.lock.unlock()
                    if waitInflightSince == nil { waitInflightSince = Date() }
                    try await Task.sleep(for: .milliseconds(60))
                    continue
                }
                if let since = waitInflightSince {
                    waitInflightSince = nil
                    let w = Date().timeIntervalSince(since)
                    if w > 1, DYStreamStore.shared.isCurrent(e.id) {
                        DYLiveModel.log("DDSTREAMWAIT \(e.id.suffix(6)) at=\(cursor / 1024)KB 等别的请求下这段 \(Int(w * 1000))ms")
                    }
                }

                var allowed = DYStreamPlan.allowedEnd(for: cursor, horizon: horizon, windows: e.windows)



                if starving, cursor < horizon + 2 * 1024 * 1024 {
                    allowed = max(allowed, min(total, cursor + DYStreamPlan.minFetchBytes))
                }
                var fetch = DYStreamPlan.nextFetch(need: cursor, ranges: e.ranges, total: total, allowed: allowed)
                if let f = fetch, let busy = e.inflight.map(\.lowerBound).filter({ $0 > f.lowerBound && $0 < f.upperBound }).min() {
                    fetch = f.lowerBound..<busy
                }
                if let f = fetch { e.inflight.append(f) }
                e.lock.unlock()
                guard let fetch else {


                    e.lock.lock()
                    let shapeNow = e.shape, inWindow = e.windows.contains(where: { $0.contains(cursor) })
                    e.lock.unlock()

                    if parks >= 2, starving, cursor > horizon + DYStreamPlan.jumpSlack,
                       let shape = shapeNow, !inWindow {
                        e.lock.lock(); e.windows = Array((e.windows + [DYStreamPlan.jumpWindow(from: cursor, shape: shape)]).suffix(4)); e.lock.unlock()
                        DYLiveModel.log("DDSTREAMJUMP \(e.id.suffix(6)) 挂起太久开跳读窗口 at=\(cursor / 1024)KB horizon=\(horizon / 1024)KB pos=\(String(format: "%.1f", DYStreamStore.shared.position(e.id) ?? -1))")
                        parks = 0
                        continue
                    }
                    let parkT0 = Date()
                    parks += 1
                    #if DEBUG
                    if parks == 1 || parks % 8 == 0, DYStreamStore.shared.isCurrent(e.id) {
                        DYLiveModel.log("DDSTREAMPARKN \(e.id.suffix(6)) n=\(parks) at=\(cursor / 1024)KB allowed=\(allowed / 1024)KB horizon=\(horizon / 1024)KB starving=\(starving) pos=\(String(format: "%.1f", DYStreamStore.shared.position(e.id) ?? -1)) windows=\(e.windows.map { "\($0.lowerBound / 1024)-\($0.upperBound / 1024)" })")
                    }
                    #endif
                    try await park(seconds: 2)
                    if Date().timeIntervalSince(parkT0) > 1 {
                        DYLiveModel.log("DDSTREAMPARK \(e.id.suffix(6)) cur=\(DYStreamStore.shared.isCurrent(e.id)) pos=\(String(format: "%.1f", DYStreamStore.shared.position(e.id) ?? -1)) at=\(cursor / 1024)KB allowed=\(allowed / 1024)KB horizon=\(horizon / 1024)KB waited=\(Int(Date().timeIntervalSince(parkT0) * 1000))ms")
                    }
                    continue
                }
                defer { e.lock.lock(); e.inflight.removeAll { $0 == fetch }; e.lock.unlock() }
                var fed = cursor
                do {
                    try await download(e, fetch) { data in

                        let room = end - fed
                        guard room > 0 else { return }
                        let piece = Int64(data.count) <= room ? data : data.prefix(Int(room))
                        dr.respond(with: piece)
                        if fed == cursor { DYStreamStore.shared.noteFirstByte(e.id, src: "net") }
                        fed += Int64(piece.count)
                    }
                } catch where DYChunkStream.isRevive(error) && revives < 3 {

                    revives += 1
                    cursor = fed
                    continue
                }

                cursor = fed
            }
            req.finishLoading()
        } catch is CancellationError {

        } catch {
            if !Task.isCancelled {
                DYLiveModel.log("DDSTREAM err \(e.id.suffix(6)) \((error as NSError).domain)/\((error as NSError).code)")
                req.finishLoading(with: error)
            }
        }
    }


    private func ensureInfo(_ e: DYStreamEntry, cacheOnly: Bool = false) async throws {
        e.lock.lock()
        if e.total != nil { e.lock.unlock(); return }
        let t: Task<Void, Error>
        if let running = e.infoTask { t = running } else {
            t = Task { try await self.download(e, 0..<DYStreamPlan.probeBytes, cacheOnly: cacheOnly, sink: nil) }
            e.infoTask = t
        }
        e.lock.unlock()
        do { try await t.value } catch {
            e.lock.lock(); if e.infoTask == t { e.infoTask = nil }; e.lock.unlock()
            if !cacheOnly, error is DownloadError { try await ensureInfo(e); return }
            throw error
        }
    }


    private enum DownloadError: Error { case cacheBudget }

    private func download(_ e: DYStreamEntry, _ range: Range<Int64>, cacheOnly: Bool = false, sink: ((Data) -> Void)?) async throws {
        var lastError: Error = URLError(.badServerResponse)
        e.lock.lock()

        var candidates = e.source.map { [e.resolved, $0].compactMap { $0 } } ?? e.sources
        if let s = e.source, !candidates.contains(s) { candidates.append(s) }
        if e.source != nil { candidates += e.sources.filter { !candidates.contains($0) } }
        let knownTotal = e.total
        e.lock.unlock()
        guard range.lowerBound >= 0, !range.isEmpty,
              range.upperBound - range.lowerBound <= DYStreamPlan.chunkBytes else { throw URLError(.badServerResponse) }
        if cacheOnly, !DYStreamStore.shared.canCache(e, range: range) { throw DownloadError.cacheBudget }
        for target in candidates {
            try Task.checkCancellation()
            var r = URLRequest(url: target)
            DYMedia.headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
            r.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
            r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            do {


                let chunks = try DYChunkStream(session: session, request: r, maximumBytes: range.upperBound - range.lowerBound)

                chunks.onMetrics = { m in
                    guard DYStreamStore.shared.isCurrent(e.id), let t = m.transactionMetrics.last else { return }
                    func ms(_ a: Date?, _ b: Date?) -> Int { guard let a, let b else { return -1 }; return Int(b.timeIntervalSince(a) * 1000) }
                    DYLiveModel.log("DDSTREAMCONN \(e.id.suffix(6)) at=\(range.lowerBound / 1024)KB reused=\(t.isReusedConnection) dns=\(ms(t.domainLookupStartDate, t.domainLookupEndDate)) connect=\(ms(t.connectStartDate, t.connectEndDate)) tls=\(ms(t.secureConnectionStartDate, t.secureConnectionEndDate)) ttfb=\(ms(t.requestStartDate, t.responseStartDate)) proto=\(t.networkProtocolName ?? "-") host=\(t.request.url?.host ?? "-")")
                }
                let cid = ObjectIdentifier(chunks)
                track(chunks)
                defer { chunks.cancel(); untrack(cid) }
                let netT0 = Date()
                let resp = try await chunks.response()
                let ttfb = Int(Date().timeIntervalSince(netT0) * 1000)
                defer {

                    if DYStreamStore.shared.isCurrent(e.id) {
                        let ms = max(1, Int(Date().timeIntervalSince(netT0) * 1000))
                        let kb = (range.upperBound - range.lowerBound) / 1024
                        DYLiveModel.log("DDSTREAMNET \(e.id.suffix(6)) \((resp as? HTTPURLResponse)?.statusCode ?? -1) at=\(range.lowerBound / 1024)KB len=\(kb)KB ttfb=\(ttfb)ms total=\(ms)ms \(kb * 1000 / Int64(ms))KB/s sink=\(sink != nil)")
                    }
                }
                guard let http = resp as? HTTPURLResponse, http.statusCode == 206,
                      let parsed = DYStreamPlan.contentRange(http.value(forHTTPHeaderField: "Content-Range"), requested: range),
                      http.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true else {
                    throw URLError(.badServerResponse)
                }
                let total = parsed.total
                if let knownTotal, knownTotal != total { throw URLError(.badServerResponse) }
                let length = parsed.range.upperBound - parsed.range.lowerBound
                if let rawLength = http.value(forHTTPHeaderField: "Content-Length") {
                    guard !rawLength.isEmpty, rawLength.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                          Int64(rawLength) == length else { throw URLError(.badServerResponse) }
                }
                var budget = try DYResponseBodyBudget(maximum: range.upperBound - range.lowerBound, expected: length)
                var body = Data()
                body.reserveCapacity(Int(length))
                #if DEBUG
                let throttle = Double(ProcessInfo.processInfo.environment["RETIK_NETKBPS"] ?? "") ?? 0
                #endif
                try await withTaskCancellationHandler {
                    for try await chunk in chunks.data {
                        try Task.checkCancellation()
                        try budget.accept(chunk.count)
                        body.append(chunk)
                        #if DEBUG
                        if throttle > 0 { try await DYNetThrottle.take(chunk.count, kbps: throttle) }
                        #endif
                    }
                    try Task.checkCancellation()
                } onCancel: { chunks.cancel() }
                try budget.finish()
                e.lock.lock()
                let consistent = e.total == nil || e.total == total
                if consistent {
                    e.total = total
                    if e.source == nil { e.source = target }
                    if let final = http.url, final != target { e.resolved = final }
                }
                e.lock.unlock()
                guard consistent else { throw URLError(.badServerResponse) }
                let saved = DYStreamStore.shared.store(body, at: parsed.range.lowerBound, entry: e)
                DYStreamStore.shared.noteFetched(Int64(body.count))
                if cacheOnly && !saved { throw DownloadError.cacheBudget }
                sink?(body)
                if saved { DYStreamStore.shared.finishIfComplete(e) }
                else { DYStreamStore.shared.scheduleTrim() }
                return
            } catch {
                if error is DownloadError { throw error }
                if error is CancellationError || Task.isCancelled { throw CancellationError() }


                if DYChunkStream.isRevive(error) { throw error }
                if target == e.resolved { e.lock.lock(); e.resolved = nil; e.lock.unlock() }
                lastError = error
            }
        }
        throw lastError
    }
}



#if DEBUG

enum DYNetThrottle {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var next = Date.distantPast
    static func take(_ bytes: Int, kbps: Double) async throws {
        lock.lock()
        let now = Date()
        let start = max(now, next)
        next = start.addingTimeInterval(Double(bytes) / (kbps * 1024))
        let wait = next.timeIntervalSince(now)
        lock.unlock()
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
    }
}
#endif

enum DDSeekProbe {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hits = 0, misses = 0, jumps: [String] = []
    static func peek(miss: Bool) { lock.lock(); if miss { misses += 1 } else { hits += 1 }; lock.unlock() }
    static func jump(_ id: String, at offset: Int64, shape: DYStreamPlan.Shape) {
        let sec = Double(offset - shape.mediaStart) / shape.bytesPerSecond
        lock.lock(); jumps.append(String(format: "%.0fs", sec)); if jumps.count > 8 { jumps.removeFirst() }; lock.unlock()
    }

    static func drain() -> String {
        lock.lock(); defer { hits = 0; misses = 0; jumps = []; lock.unlock() }
        return "peekHit=\(hits) peekMiss=\(misses) jumps=[\(jumps.joined(separator: ","))]"
    }
}


final class DYChunkStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let data: AsyncThrowingStream<Data, Error>
    private let cont: AsyncThrowingStream<Data, Error>.Continuation
    private var task: URLSessionDataTask?
    private let lock = NSLock()
    private var respCont: CheckedContinuation<URLResponse, Error>?
    private var gotResponse: URLResponse?
    private var failed: Error?
    private var streamFinished = false

    private var bodyBudget: DYResponseBodyBudget
    private var payload = Data()

    init(session: URLSession, request: URLRequest, maximumBytes: Int64) throws {
        bodyBudget = try DYResponseBodyBudget(maximum: maximumBytes)
        var c: AsyncThrowingStream<Data, Error>.Continuation!
        data = AsyncThrowingStream(bufferingPolicy: .bufferingOldest(1)) { c = $0 }
        cont = c
        super.init()
        let t = session.dataTask(with: request)
        t.delegate = self
        task = t
        t.resume()
    }

    func response() async throws -> URLResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (k: CheckedContinuation<URLResponse, Error>) in
                lock.lock()
                if let r = gotResponse { lock.unlock(); k.resume(returning: r); return }
                if let e = failed { lock.unlock(); k.resume(throwing: e); return }
                respCont = k
                lock.unlock()
            }
        } onCancel: { self.cancel() }
    }

    func cancel() { task?.cancel() }

    private var revived = false
    var onMetrics: ((URLSessionTaskMetrics) -> Void)?
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        onMetrics?(metrics)
    }
    static func isRevive(_ error: Error) -> Bool {
        let n = error as NSError
        return n.domain == NSURLErrorDomain && n.code == URLError.networkConnectionLost.rawValue && n.userInfo["dd.revive"] as? Bool == true
    }

    func abortForRevive() {
        lock.lock(); revived = true; lock.unlock()
        task?.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              response.expectedContentLength <= bodyBudget.maximum else {
            fail(URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        }
        lock.lock(); gotResponse = response; let k = respCont; respCont = nil; lock.unlock()
        k?.resume(returning: response)
        completionHandler(.allow)
    }

    private func fail(_ error: Error) {
        lock.lock()
        guard !streamFinished else { lock.unlock(); return }
        failed = error; streamFinished = true
        let k = respCont; respCont = nil
        lock.unlock()
        task?.cancel()
        k?.resume(throwing: error)
        cont.finish(throwing: error)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !streamFinished else { lock.unlock(); dataTask.cancel(); return }
        do { try bodyBudget.accept(data.count) } catch {
            lock.unlock(); fail(error); return
        }
        payload.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if let active = self.task, active === task { self.task = nil }
        let k = respCont; respCont = nil
        let shouldFinish = !streamFinished
        streamFinished = true
        var completionError = error
        if revived { completionError = URLError(.networkConnectionLost, userInfo: ["dd.revive": true]) }
        if completionError == nil, shouldFinish, payload.isEmpty { completionError = URLError(.badServerResponse) }
        if let completionError { failed = completionError }
        let body = payload
        payload = Data()
        lock.unlock()
        if let completionError {
            k?.resume(throwing: completionError)
            if shouldFinish { cont.finish(throwing: (completionError as? URLError)?.code == .cancelled ? CancellationError() : completionError) }
            return
        }
        guard shouldFinish else { return }
        k?.resume(throwing: URLError(.badServerResponse))
        switch cont.yield(body) {
        case .enqueued:
            cont.finish()
        case .dropped:
            cont.finish(throwing: URLError(.dataLengthExceedsMaximum))
        case .terminated:
            break
        @unknown default:
            cont.finish(throwing: URLError(.unknown))
        }
    }
}
