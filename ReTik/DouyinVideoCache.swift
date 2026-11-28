import AVFoundation
import Foundation
import Synchronization


struct DYFeedSession: Codable {
    var items: [DYAweme]
    var currentID: String
    var positions: [String: Double]

    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("feed-session.json")
    }
    static func load() -> DYFeedSession? {
        guard let data = try? Data(contentsOf: url),
              let session = try? JSONDecoder().decode(Self.self, from: data),
              session.items.contains(where: { $0.id == session.currentID }) else { return nil }
        return session
    }
    private static let saveQueue = DispatchQueue(label: "retik.feed.session", qos: .utility)
    private static let pendingLock = NSLock()
    nonisolated(unsafe) private static var pending: DYFeedSession?

    func saveInBackground() {
        Self.pendingLock.lock()
        let scheduled = Self.pending != nil
        Self.pending = self
        Self.pendingLock.unlock()
        guard !scheduled else { return }
        Self.saveQueue.async {
            Self.pendingLock.lock()
            let s = Self.pending
            Self.pending = nil
            Self.pendingLock.unlock()
            s?.save()
        }
    }

    func save() {
        guard items.contains(where: { $0.id == currentID }),
              let data = try? JSONEncoder().encode(self) else { return }
        do { try data.write(to: Self.url, options: .atomic) }
        catch { DYLiveModel.log("DDSESSION 保存失败 \(error.localizedDescription)") }
    }
}

actor DYVideoCache {
    static let shared = DYVideoCache()
    static let defaultCount = 10

    static let maxDuration: Double = 1800

    static let longThreshold: Double = 600

    static let watchedKeep = 3

    static let sizeCap: Double = 400 * 1024 * 1024

    static let blockingDuration: Double = 90

    static let headPrefetch = 2
    static let assumeBitsPerSecond: Double = 2_500_000
    static let maxBytes = 2 * 1024 * 1024 * 1024

    struct Entry: Codable {
        var aweme: DYAweme
        var watched: Bool
        var added: Double
        var bytes: Int
    }
    nonisolated static let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dd-videos", isDirectory: true)
    nonisolated static var indexURL: URL { dir.appendingPathComponent("index.json") }
    nonisolated static func fileURL(_ id: String) -> URL { dir.appendingPathComponent("\(id).mp4") }
    private nonisolated static var headIndexURL: URL { dir.appendingPathComponent("heads.json") }
    private nonisolated static func headURL(_ id: String) -> URL { dir.appendingPathComponent("\(id).head") }
    private nonisolated static func headFiles() -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
        return (files ?? []).filter { $0.pathExtension == "head" }
    }


    nonisolated static let limit = defaultCount


    nonisolated static func localURL(_ id: String) -> URL? {
        DYOfflineVideoStore.localURL(id) ?? automaticURL(id)
    }

    private nonisolated static func automaticURL(_ id: String) -> URL? {
        let f = fileURL(id)
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    private nonisolated static func readIndex() -> [Entry]? {
        guard let data = try? Data(contentsOf: indexURL) else { return nil }
        return try? JSONDecoder().decode([Entry].self, from: data)
    }


    nonisolated static func pendingSnapshot() -> [DYAweme] {
        (readIndex() ?? []).filter { !$0.watched && automaticURL($0.aweme.id) != nil }.map(\.aweme)
    }


    private static let downloadCount = Mutex(0)
    nonisolated static var activeDownloads: Int { downloadCount.withLock { $0 } }

    private var entries: [Entry]
    private var job: Task<Void, Never>?
    private var jobID: String?
    private var focusedItems: [DYAweme] = []
    private var longCompletion: Task<Void, Never>?
    private var failed: Set<String> = []


    private var watchedIDs: Set<String> = []
    private var prepared = false
    private var clearing = false
    private var manualBatch = false
    private var offlineLibraryRevision = 0
    private var playbackWaiting = false
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 600
        cfg.waitsForConnectivity = false
        cfg.urlCache = nil
        session = URLSession(configuration: cfg)
        entries = (Self.readIndex() ?? []).filter { Self.automaticURL($0.aweme.id) != nil }
    }

    func setPlaybackWaiting(_ v: Bool) { playbackWaiting = v }


    nonisolated func reportPlaybackWaiting(_ v: Bool) {
        Task { await setPlaybackWaiting(v) }
    }

    private func waitWhilePlaybackWaiting() async {
        for _ in 0..<40 where playbackWaiting && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    func focus(current: DYAweme?, ahead: [DYAweme]) {
        guard !clearing, !manualBatch else { return }


        let whole = DYNetPolicy.current.whole
        if DYStream.enabled, DYNetPath.shared.cellular, whole == 0 {
            job?.cancel(); job = nil; jobID = nil
            prepare()
            return
        }
        prepare()
        let previous = job
        guard Self.limit > 0 else {
            previous?.cancel()
            longCompletion?.cancel()
            jobID = nil
            focusedItems = []
            evict()
            save()
            return
        }
        guard let target = current ?? ahead.first else { return }
        let rest = current == nil ? Array(ahead.dropFirst()) : ahead
        let follow = Array(rest.prefix(whole))
        let candidates = [target] + follow
        focusedItems = candidates
        if jobID == target.id { return }
        previous?.cancel()
        jobID = target.id


        let plan = (whole == 0 ? [] : Self.plan(current: target, ahead: follow))
            .filter { !(DYStream.enabled && current != nil && $0 == target.id) }

        let heads = DYStream.enabled
            ? Array(rest.prefix(2)).filter { $0.images.isEmpty && $0.play != nil && Self.localURL($0.id) == nil }
            : []
        job = Task { [weak self] in
            await previous?.value
            guard self != nil else { return }
            for a in heads {
                guard !Task.isCancelled else { return }
                if let u = a.play.flatMap(URL.init(string:)) { await DYStreamLoader.shared.fillHead(a, remote: u) }
            }
            guard let self else { return }
            for id in plan {
                guard !Task.isCancelled else { return }
                if let item = candidates.first(where: { $0.id == id }) {
                    await self.store(item)
                }
            }
        }
    }




    nonisolated static func plan(current: DYAweme, ahead: [DYAweme]) -> [String] {
        func playable(_ a: DYAweme) -> Bool { a.images.isEmpty && a.play != nil }
        func quick(_ a: DYAweme) -> Bool { a.duration > 0 && a.duration <= blockingDuration }

        func cacheable(_ a: DYAweme) -> Bool {
            a.duration > 0 && a.duration <= maxDuration
                && a.duration * assumeBitsPerSecond / 8 <= sizeCap
        }
        let next = Array(ahead.prefix(1)), later = Array(ahead.dropFirst())


        let currentIsLong = current.duration > longThreshold && localURL(current.id) == nil
        let order = (currentIsLong ? [] : [current]) + next + later
        var out: [String] = []
        for a in order where playable(a) && quick(a) && cacheable(a) && !out.contains(a.id) { out.append(a.id) }
        for a in order where playable(a) && !quick(a) && cacheable(a) && !out.contains(a.id) { out.append(a.id) }
        return out
    }

    private func store(_ item: DYAweme) async {
        guard Self.localURL(item.id) == nil, !failed.contains(item.id) else { return }
        await waitWhilePlaybackWaiting()
        guard !Task.isCancelled, Self.limit > 0 else { return }


        if DYStream.enabled, let remote = item.play.flatMap(URL.init(string:)) {
            let t0 = Date()
            if await DYStreamLoader.shared.fillWhole(item, remote: remote) {

                for _ in 0..<20 where Self.localURL(item.id) == nil { try? await Task.sleep(for: .milliseconds(50)) }
                DYLiveModel.log("DDCACHE ok \(item.id) via-stream \(String(format: "%.1f", Date().timeIntervalSince(t0)))s total=\(entries.count)")
            } else if !Task.isCancelled {
                failed.insert(item.id)
            }
            return
        }
        await storeFull(item)
    }

    private func downloadURLs(_ item: DYAweme) -> [URL] {
        [item.play, item.playAlt, item.playFast].compactMap { $0 }.compactMap { URL(string: $0) }
    }


    private static let segments = 4

    private static let segmentMinBytes = 6 * 1024 * 1024



    func completeLong(id: String) async {
        guard !clearing, !manualBatch, Self.limit > 0, longCompletion == nil,
              Self.localURL(id) == nil,
              let item = focusedItems.first(where: { $0.id == id }) else { return }
        let head = Self.headURL(id)
        guard let bytes = try? head.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 120_000 else { return }
        let completion = Task {
            await waitWhilePlaybackWaiting()
            await storeFull(item, fromHead: head)
        }
        longCompletion = completion
        await completion.value
        longCompletion = nil
    }

    private func storeFull(_ item: DYAweme, fromHead head: URL? = nil) async {
        let fm = FileManager.default
        let t0 = Date()
        Self.downloadCount.withLock { $0 += 1 }
        defer { Self.downloadCount.withLock { $0 -= 1 } }

        let urls = downloadURLs(item)
        for url in head == nil ? urls[...] : urls.prefix(1) {
            guard !Task.isCancelled else { return }
            let staging = DYStorageFiles.videoWorkDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: staging) }
                let file = try await downloadParallel(url, staging: staging, maximumBytes: Int(Self.sizeCap), fromHead: head)
                defer { try? fm.removeItem(at: file) }
                try Task.checkCancellation()
                guard Self.limit > 0 else { return }
                let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard bytes > 50_000, bytes <= Int(Self.sizeCap) else { continue }
                try fm.createDirectory(at: Self.dir, withIntermediateDirectories: true)
                let destination = Self.fileURL(item.id)
                guard Self.localURL(item.id) == nil else { return }
                try fm.moveItem(at: file, to: destination)
                if let head { try? fm.removeItem(at: head) }
                entries.removeAll { $0.aweme.id == item.id }
                entries.append(Entry(aweme: item, watched: watchedIDs.contains(item.id), added: Date().timeIntervalSince1970, bytes: bytes))
                evict()
                save()

                DYStreamStore.shared.dropPartial(item.id)
                DYLiveModel.log("DDCACHE ok \(item.id) \(bytes / 1024)KB host=\(url.host ?? "-") \(String(format: "%.1f", Date().timeIntervalSince(t0)))s total=\(entries.count)")
                return
            } catch {
                if Task.isCancelled { return }
                DYLiveModel.log("DDCACHE fail host=\(url.host ?? "-") \(error.localizedDescription)")
            }
        }
        if head == nil, !Task.isCancelled { failed.insert(item.id) }
    }

    func beginOfflineBatch() async {
        manualBatch = true
        await stopAutomaticWork()
        _ = DYStorageFiles.removeIfPresent(DYOfflineVideoStore.stagingDirectory)
    }

    func endOfflineBatch() {
        manualBatch = false
    }

    func offlinePlaybackItems() -> (saved: [DYAweme], automatic: [DYAweme]) {

        let list = Self.readIndex() ?? entries
        let available = list.filter { Self.automaticURL($0.aweme.id) != nil }
        return (DYOfflineVideoStore.snapshot(),
                available.filter { !$0.watched }.map(\.aweme) + available.filter(\.watched).map(\.aweme))
    }

    func offlineItems() -> [DYAweme] { DYOfflineVideoStore.snapshot() }
    func removeOfflineItems() -> Bool { DYOfflineVideoStore.removeAll() }

    func refreshOfflineRetention() -> (revision: Int, library: DYOfflineVideoStore.Library) {
        offlineLibraryRevision += 1
        return (offlineLibraryRevision, DYOfflineVideoStore.refreshRetention())
    }

    func recordOfflinePlayback(_ id: String, completed: Bool) -> (revision: Int, library: DYOfflineVideoStore.Library)? {
        guard let library = DYOfflineVideoStore.recordPlayback(id: id, completed: completed) else { return nil }
        offlineLibraryRevision += 1
        return (offlineLibraryRevision, library)
    }

    func saveOffline(_ video: DYAweme, wifiOnly: Bool = false) async throws {
        if DYOfflineVideoStore.localURL(video.id) != nil { return }
        try Task.checkCancellation()
        let fm = FileManager.default
        let available = DYOfflineVideoStore.availableBytes() ?? Int.max
        guard available > 0 else { throw CocoaError(.fileWriteOutOfSpace) }
        if let file = Self.automaticURL(video.id),
           (try? await offlinePlayable(file)) == true,
           Self.automaticURL(video.id) != nil {
            try Task.checkCancellation()
            let staging = DYOfflineVideoStore.stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }
            try DYOfflineVideoStore.save(video, file: file, copying: true, staging: staging)
            return
        }

        await waitWhilePlaybackWaiting()
        for url in downloadURLs(video) {
            try Task.checkCancellation()
            let staging = DYOfflineVideoStore.stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }
            do {
                let file = try await downloadParallel(url, staging: staging, maximumBytes: available, wifiOnly: wifiOnly)
                defer { try? fm.removeItem(at: file) }
                try Task.checkCancellation()
                let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard bytes > 50_000 else { continue }
                guard bytes <= available else { throw CocoaError(.fileWriteOutOfSpace) }
                let stagedVideo = staging.appendingPathComponent("source.mp4")
                try fm.moveItem(at: file, to: stagedVideo)

                guard try await offlinePlayable(stagedVideo) else { continue }
                try DYOfflineVideoStore.save(video, file: stagedVideo, copying: false, staging: staging)
                return
            } catch {
                try Task.checkCancellation()
                if (error as? URLError)?.code == .dataLengthExceedsMaximum
                    || (error as? CocoaError)?.code == .fileWriteOutOfSpace {
                    throw CocoaError(.fileWriteOutOfSpace)
                }
            }
        }
        throw URLError(.cannotDecodeContentData)
    }

    private func offlinePlayable(_ file: URL) async throws -> Bool {
        let asset = AVURLAsset(url: file)
        guard try await asset.load(.isPlayable) else { return false }
        return try await !asset.loadTracks(withMediaType: .video).isEmpty
    }


    private func downloadParallel(_ url: URL, staging: URL, maximumBytes: Int, wifiOnly: Bool = false,
                                  fromHead head: URL? = nil) async throws -> URL {
        var request = URLRequest(url: url)
        request.allowsCellularAccess = !wifiOnly
        DYMedia.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        var probe = request
        probe.setValue("bytes=0-0", forHTTPHeaderField: "Range")

        let (first, response) = try await session.download(for: probe)
        let http = response as? HTTPURLResponse
        if http?.statusCode == 200 { return first }
        try? FileManager.default.removeItem(at: first)
        guard http?.statusCode == 206 else { throw URLError(.badServerResponse) }
        let range = http?.value(forHTTPHeaderField: "Content-Range")
        let total = range?.split(separator: "/").last.flatMap { Int($0) } ?? 0
        guard total <= maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }

        let headBytes = try head?.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if headBytes == 0, total <= Self.segmentMinBytes {
            let (file, response) = try await session.download(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                try? FileManager.default.removeItem(at: file)
                throw URLError(.badServerResponse)
            }
            return file
        }

        guard total > headBytes else { throw URLError(.badServerResponse) }
        let session = session
        let remaining = total - headBytes
        let count = headBytes == 0 ? Self.segments : min(Self.segments, max(1, remaining / (4 << 20)))
        let partSize = remaining / count
        let parts = try await withThrowingTaskGroup(of: (Int, URL).self) { group in
            for index in 0..<count {
                let low = headBytes + index * partSize
                let high = index == count - 1 ? total - 1 : low + partSize - 1
                var partRequest = request
                partRequest.setValue("bytes=\(low)-\(high)", forHTTPHeaderField: "Range")
                let rangedRequest = partRequest
                group.addTask {
                    let (file, response) = try await session.download(for: rangedRequest)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse, http.statusCode == 206,
                          http.value(forHTTPHeaderField: "Content-Range")?.lowercased() == "bytes \(low)-\(high)/\(total)",
                          try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == high - low + 1 else {
                        throw URLError(.badServerResponse)
                    }
                    let part = staging.appendingPathComponent(String(index))
                    try FileManager.default.moveItem(at: file, to: part)
                    return (index, part)
                }
            }
            var parts: [(Int, URL)] = []
            for try await part in group { parts.append(part) }
            return parts.sorted { $0.0 < $1.0 }.map(\.1)
        }

        let joined = staging.appendingPathComponent("full")
        if let head {
            try FileManager.default.copyItem(at: head, to: joined)
        } else {
            FileManager.default.createFile(atPath: joined.path, contents: nil)
        }
        let output = try FileHandle(forWritingTo: joined)
        defer { try? output.close() }
        if head != nil { _ = try output.seekToEnd() }
        for part in parts {
            let input = try FileHandle(forReadingFrom: part)
            defer { try? input.close() }
            while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: chunk)
            }
            try FileManager.default.removeItem(at: part)
        }
        guard try output.offset() == UInt64(total) else { throw URLError(.badServerResponse) }
        return joined
    }


    func adoptStreamed(_ item: DYAweme, file: URL, bytes: Int) {
        let fm = FileManager.default
        let destination = Self.fileURL(item.id)
        guard Self.localURL(item.id) == nil, bytes > 50_000 else { return }
        try? fm.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        do { try fm.linkItem(at: file, to: destination) } catch {
            guard (try? fm.copyItem(at: file, to: destination)) != nil else { return }
        }
        entries.removeAll { $0.aweme.id == item.id }

        entries.append(Entry(aweme: item, watched: watchedIDs.contains(item.id), added: Date().timeIntervalSince1970, bytes: bytes))
        evict()
        save()

        DYStreamStore.shared.dropPartial(item.id)
    }

    func markWatched(_ id: String) {
        watchedIDs.insert(id)
        guard let i = entries.firstIndex(where: { $0.aweme.id == id }), !entries[i].watched else { return }
        entries[i].watched = true
        save()
    }

    private func stopAutomaticWork() async {
        let pendingJob = job
        let pendingCompletion = longCompletion
        pendingJob?.cancel()
        pendingCompletion?.cancel()
        await pendingJob?.value
        await pendingCompletion?.value
        job = nil
        jobID = nil
    }

    func clear() async -> Int {
        await clearAutomaticCache().bytes
    }

    func clearForStorage() async -> Bool {
        await clearAutomaticCache().removed
    }

    private func clearAutomaticCache() async -> (bytes: Int, removed: Bool) {
        guard !clearing else { return (0, false) }
        clearing = true
        defer { clearing = false }
        await stopAutomaticWork()
        failed.removeAll()
        let heads = Self.headFiles()
        let headBytes = heads.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let bytes = entries.reduce(headBytes) { $0 + $1.bytes }
        DYStreamStore.shared.clearAll()
        let removed = DYStorageFiles.removeIfPresent(Self.dir)
        entries.removeAll { Self.automaticURL($0.aweme.id) == nil }
        let removedTemporary = DYStorageFiles.removeVideoWork()
        return (removed ? bytes : 0, removed && removedTemporary)
    }

    private func prepare() {
        guard !prepared else { return }
        prepared = true
        _ = DYStorageFiles.removeIfPresent(DYStorageFiles.videoWorkDirectory)
        if !manualBatch { _ = DYStorageFiles.removeIfPresent(DYOfflineVideoStore.stagingDirectory) }

        let retained = Set(entries.map { Self.fileURL($0.aweme.id).lastPathComponent }
                           + [Self.indexURL.lastPathComponent, Self.headIndexURL.lastPathComponent])
        if let files = try? FileManager.default.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension != "head" && !retained.contains(file.lastPathComponent)
                && file.lastPathComponent != DYStreamStore.dir.lastPathComponent {
                _ = DYStorageFiles.removeIfPresent(file)
            }
        }
    }


    private func evict() {

        var watched = entries.filter(\.watched).count
        while watched > Self.watchedKeep, let idx = entries.firstIndex(where: \.watched) {
            let e = entries.remove(at: idx)
            try? FileManager.default.removeItem(at: Self.fileURL(e.aweme.id))
            watched -= 1
        }
        let lim = max(Self.limit, 0)
        while entries.count > lim || entries.reduce(0, { $0 + $1.bytes }) > Self.maxBytes {
            let idx = entries.firstIndex(where: \.watched) ?? 0
            let e = entries.remove(at: idx)
            try? FileManager.default.removeItem(at: Self.fileURL(e.aweme.id))
        }
    }


    func purgeWatched() {
        prepare()
        let stale = entries.filter(\.watched)
        for entry in stale { _ = DYStorageFiles.removeIfPresent(Self.fileURL(entry.aweme.id)) }
        entries.removeAll(where: \.watched)
        evict()
        save()
    }


    func purgeHeads() {
        for head in Self.headFiles() { _ = DYStorageFiles.removeIfPresent(head) }
        _ = DYStorageFiles.removeIfPresent(Self.headIndexURL)
    }

    private func save() {
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: Self.indexURL, options: .atomic) }
    }
}
