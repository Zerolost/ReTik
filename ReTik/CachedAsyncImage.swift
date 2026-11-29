import SwiftUI
import CryptoKit
import ImageIO





final class ImageCache {
    static let shared = ImageCache()
    static let diskLimit = 96 * 1024 * 1024
    private let cache = NSCache<NSURL, UIImage>()
    private var trimScheduled = false

    private var inflight: [URL: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    private let diskDir: URL
    private let io = DispatchQueue(label: "imagecache.disk", qos: .utility)


    func clear() async -> Bool {
        cache.removeAllObjects()
        let directory = diskDir
        return await withCheckedContinuation { continuation in
            io.async { continuation.resume(returning: DYStorageFiles.resetCacheDirectory(directory)) }
        }
    }

    init() {
        cache.countLimit = 160
        cache.totalCostLimit = 64 * 1024 * 1024
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        diskDir = caches.appendingPathComponent("ImageCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        trimDiskCache()
    }







    private func diskPath(_ url: URL) -> URL {
        let name = SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return diskDir.appendingPathComponent(name)
    }




    private func trimDiskCache(limit: Int = ImageCache.diskLimit) {
        let shouldSchedule = lock.withLock {
            guard !trimScheduled else { return false }
            trimScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        let dir = diskDir
        io.async { [weak self] in
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            if let files = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: keys, options: .skipsHiddenFiles
            ) {
                var rows: [(url: URL, size: Int, date: Date)] = []
                var total = 0
                for f in files {
                    guard let v = try? f.resourceValues(forKeys: Set(keys)),
                          let size = v.fileSize else { continue }
                    rows.append((f, size, v.contentModificationDate ?? .distantPast))
                    total += size
                }
                if total > limit {
                    let target = limit * 4 / 5
                    for row in rows.sorted(by: { $0.date < $1.date }) {
                        if total <= target { break }
                        try? fm.removeItem(at: row.url)
                        total -= row.size
                    }
                }
            }
            self?.lock.withLock { self?.trimScheduled = false }
        }
    }





    func memoryCached(_ url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }


    func diskCachedAsync(_ url: URL) async -> UIImage? {
        let path = diskPath(url)
        guard let data = DYBoundedImageData.cachedData(at: path) else { return nil }
        guard let img = UIImage(data: data) else { return nil }
        let cost = img.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(img, forKey: url as NSURL, cost: cost)
        return img
    }


    func diskData(_ url: URL) -> Data? {
        DYBoundedImageData.cachedData(at: diskPath(url))
    }

    func storeMemory(_ img: UIImage, for key: URL, cost: Int) {
        cache.setObject(img, forKey: key as NSURL, cost: cost)
    }


    func cached(_ url: URL) -> UIImage? { memoryCached(url) }


    func load(_ url: URL) async -> UIImage? {
        if let hit = memoryCached(url) { return hit }



        var created = false
        let task: Task<UIImage?, Never> = lock.withLock {
            if let running = inflight[url] { return running }
            created = true
            let fresh = makeLoadTask(url)
            inflight[url] = fresh
            return fresh
        }
        let result = await task.value
        guard created else { return result }
        lock.withLock { inflight[url] = nil }

        if let img = result {
            let cost = img.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            cache.setObject(img, forKey: url as NSURL, cost: cost)
        }
        return result
    }

    private func makeLoadTask(_ url: URL) -> Task<UIImage?, Never> {
        Task<UIImage?, Never> {
            do {

                if let disk = await self.diskCachedAsync(url) { return disk }
                let data: Data
                var req = URLRequest(url: url)
                req.cachePolicy = .reloadIgnoringLocalCacheData
                req.timeoutInterval = 20
                let resp: URLResponse
                (data, resp) = try await DYBoundedImageData.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard let img = UIImage(data: data) else {

                    DYLiveModel.log("DDIMG fail http=\(code) bytes=\(data.count) head=\(data.prefix(4).map { String(format: "%02x", $0) }.joined()) host=\(url.host ?? "") ext=\(url.pathExtension)")
                    return nil
                }

                let path = self.diskPath(url)
                await withCheckedContinuation { continuation in
                    self.io.async {
                        try? data.write(to: path, options: .atomic)
                        continuation.resume()
                    }
                }
                self.trimDiskCache()
                return img
            } catch {
                DYLiveModel.log("DDIMG error host=\(url.host ?? "") \((error as NSError).code)")
                return nil
            }
        }
    }
}





extension ImageCache {
    func thumbKey(_ url: URL, _ maxPixel: Int) -> URL {
        URL(string: url.absoluteString + "#thumb\(maxPixel)") ?? url
    }

    func memoryThumb(_ url: URL, maxPixel: Int) -> UIImage? {
        memoryCached(thumbKey(url, maxPixel))
    }


    func loadThumb(_ url: URL, maxPixel: Int) async -> UIImage? {
        let key = thumbKey(url, maxPixel)
        if let hit = memoryCached(key) { return hit }
        let thumb: UIImage? = await Task.detached(priority: .userInitiated) { [self] () -> UIImage? in
            var data = diskData(url)
            if data == nil, let full = await self.load(url) {
                data = diskData(url) ?? full.jpegData(compressionQuality: 0.9)
            }
            guard let data else { return nil }
            return Self.downsample(data, maxPixel: maxPixel)
        }.value
        if let thumb {
            let cost = thumb.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            storeMemory(thumb, for: key, cost: cost)
        }
        return thumb
    }

    nonisolated static func downsample(_ data: Data, maxPixel: Int) -> UIImage? {
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts) else { return nil }
        let opts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { return nil }
        return UIImage(cgImage: cg)
    }
}


enum CachedImagePhase {
    case empty
    case success(Image)
    case failure
}

struct CachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder

    private var phaseContent: ((CachedImagePhase) -> Content)?

    private var thumbnailMaxPixel: Int?


    @State private var uiImage: UIImage?

    @State private var failed = false

    init(
        url: URL?,
        thumbnailMaxPixel: Int? = nil,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
        self.thumbnailMaxPixel = thumbnailMaxPixel


        _uiImage = State(initialValue: url.flatMap { Self.memoryHit($0, thumbnailMaxPixel) })
    }

    private static func memoryHit(_ url: URL, _ maxPixel: Int?) -> UIImage? {
        if let maxPixel { return ImageCache.shared.memoryThumb(url, maxPixel: maxPixel) }
        return ImageCache.shared.memoryCached(url)
    }


    init(
        url: URL?,
        @ViewBuilder content: @escaping (CachedImagePhase) -> Content
    ) where Placeholder == EmptyView {
        self.url = url
        self.content = { content(.success($0)) }
        self.placeholder = { EmptyView() }
        self.phaseContent = content
        _uiImage = State(initialValue: url.flatMap { ImageCache.shared.memoryCached($0) })
    }

    var body: some View {



        let display = uiImage ?? url.flatMap { Self.memoryHit($0, thumbnailMaxPixel) }
        return Group {
            if let phaseContent {
                if let img = display {
                    phaseContent(.success(Image(uiImage: img)))
                } else if failed {
                    phaseContent(.failure)
                } else {
                    phaseContent(.empty)
                }
            } else if let img = display {
                content(Image(uiImage: img))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            failed = false
            guard let url else { failed = true; return }






            if let hit = Self.memoryHit(url, thumbnailMaxPixel) {
                uiImage = hit
                return
            }
            if let maxPixel = thumbnailMaxPixel {
                if let img = await ImageCache.shared.loadThumb(url, maxPixel: maxPixel) {
                    uiImage = img
                } else {
                    failed = true
                }
                return
            }
            if let img = await ImageCache.shared.load(url) {
                uiImage = img
            } else {
                failed = true
            }
        }
    }
}


struct ProgressiveImage<Content: View, Placeholder: View>: View {
    let thumbURL: URL?
    let fullURL: URL?
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var uiImage: UIImage?
    @State private var isFull = false

    init(
        thumbURL: URL?,
        fullURL: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.thumbURL = thumbURL
        self.fullURL = fullURL
        self.content = content
        self.placeholder = placeholder

        let initial = fullURL.flatMap { ImageCache.shared.memoryCached($0) }
            ?? thumbURL.flatMap { ImageCache.shared.memoryCached($0) }
        _uiImage = State(initialValue: initial)
        _isFull = State(initialValue: fullURL.flatMap { ImageCache.shared.memoryCached($0) } != nil)
    }

    var body: some View {



        let display = uiImage
            ?? fullURL.flatMap { ImageCache.shared.memoryCached($0) }
            ?? thumbURL.flatMap { ImageCache.shared.memoryCached($0) }
        return Group {
            if let img = display {
                content(Image(uiImage: img))
            } else {
                placeholder()
            }
        }
        .task(id: fullURL) {

            if !isFull, uiImage == nil, let t = thumbURL {
                if let small = await ImageCache.shared.load(t) {
                    if !isFull { uiImage = small }
                }
            }

            guard let f = fullURL else { return }
            if let big = await ImageCache.shared.load(f) {
                uiImage = big
                isFull = true
            }
        }
    }
}

final class DYBoundedImageData: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let imageLimit = 16 * 1024 * 1024

    static func cachedData(at url: URL, maxBytes: Int = imageLimit) -> Data? {
        guard maxBytes > 0, maxBytes < Int.max,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
        return data
    }

    private let lock = NSLock()
    private var budget: DYResponseBodyBudget
    private var payload = Data()
    private var response: URLResponse?
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var finished = false

    private init(maxBytes: Int) throws {
        budget = try DYResponseBodyBudget(maximum: Int64(maxBytes))
        super.init()
    }

    static func data(for request: URLRequest, maxBytes: Int = imageLimit, session: URLSession = .shared) async throws -> (Data, URLResponse) {
        let loader = try DYBoundedImageData(maxBytes: maxBytes)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { k in loader.start(request, session: session, continuation: k) }
        } onCancel: { loader.cancel() }
    }

    private func start(_ request: URLRequest, session: URLSession, continuation k: CheckedContinuation<(Data, URLResponse), Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); k.resume(throwing: CancellationError()); return }
        continuation = k
        let t = session.dataTask(with: request)
        t.delegate = self
        task = t
        lock.unlock()
        t.resume()
    }

    private func finish(_ result: Result<(Data, URLResponse), Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let k = continuation; continuation = nil
        let t = task; task = nil
        payload = Data(); response = nil
        lock.unlock()
        t?.cancel()
        k?.resume(with: result)
    }

    private func cancel() { finish(.failure(CancellationError())) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            finish(.failure(URLError(.badServerResponse))); completionHandler(.cancel); return
        }
        lock.lock()
        guard !finished else { lock.unlock(); completionHandler(.cancel); return }
        guard response.expectedContentLength <= budget.maximum else {
            lock.unlock(); finish(.failure(URLError(.dataLengthExceedsMaximum)))
            completionHandler(.cancel); return
        }
        self.response = response
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); dataTask.cancel(); return }
        do { try budget.accept(data.count) } catch {
            lock.unlock(); finish(.failure(error)); return
        }
        payload.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)); return }
        lock.lock()
        let result: Result<(Data, URLResponse), Error>
        if let response, !payload.isEmpty { result = .success((payload, response)) }
        else { result = .failure(URLError(.badServerResponse)) }
        lock.unlock()
        finish(result)
    }
}
