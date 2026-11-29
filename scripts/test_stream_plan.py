#!/usr/bin/env python3
"""边下边播的纯计算（DYStreamPlan）：区间合并、允许下载范围、下一段请求、MP4 盒子定位。
MP4 头用真机抓到的抖音样本结构（ftyp 28 + moov 706578，moov 在前）。"""
import pathlib, subprocess, tempfile, unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
PLAN = (ROOT / "ReTik" / "DYStreamPlan.swift").read_text()
STREAM = (ROOT / "ReTik" / "DYStreamCache.swift").read_text()
CACHE = (ROOT / "ReTik" / "DouyinVideoCache.swift").read_text()
PLAYER = (ROOT / "ReTik" / "ShortVideoPlayer.swift").read_text()
FEED = (ROOT / "ReTik" / "DouyinFeedView.swift").read_text()

MAIN = r'''
import Foundation
func check(_ c: Bool, _ m: String) { if !c { print("FAIL", m); exit(1) } }
typealias P = DYStreamPlan


var r: [Range<Int64>] = []
r = P.insert(0..<100, into: r)
r = P.insert(200..<300, into: r)
r = P.insert(100..<150, into: r)
check(r == [0..<150, 200..<300], "merge adjacent \(r)")
r = P.insert(140..<210, into: r)
check(r == [0..<300], "bridge \(r)")
check(P.contiguous(from: 50, in: r) == 250, "contiguous")
check(P.contiguous(from: 300, in: r) == 0, "contiguous at end")
check(P.isComplete([0..<1000], total: 1000) && !P.isComplete([0..<999], total: 1000), "complete")


let shape = P.Shape(total: 10_000_000, mediaStart: 700_000, duration: 100)
check(abs(shape.bytesPerSecond - 93_000) < 1, "bps \(shape.bytesPerSecond)")

let headW = P.horizon(shape: shape, playhead: nil, current: false, cellular: false)

check(headW == 700_000 + P.minimumMediaBytes, "head wifi \(headW)")
let bigShape = P.Shape(total: 100_000_000, mediaStart: 700_000, duration: 100)
check(P.horizon(shape: bigShape, playhead: nil, current: false, cellular: false) == 700_000 + 6 * 993_000, "head by time when larger")
let headC = P.horizon(shape: shape, playhead: nil, current: false, cellular: true)
check(P.horizon(shape: bigShape, playhead: nil, current: false, cellular: true) < P.horizon(shape: bigShape, playhead: nil, current: false, cellular: false), "cellular head smaller")

let cur = P.horizon(shape: shape, playhead: 20, current: true, cellular: false)
check(cur == 700_000 + 93_000 * 50, "current \(cur)")

let tiny = P.Shape(total: 50_000_000, mediaStart: 1000, duration: 100_000)
check(P.horizon(shape: tiny, playhead: nil, current: false, cellular: true) == 1000 + max(P.minimumHeadBytes, P.minimumMediaBytes), "min head")

check(P.horizon(shape: shape, playhead: 99, current: true, cellular: false) == shape.total, "clamp total")


let have: [Range<Int64>] = [0..<1_000_000, 1_500_000..<2_000_000]
check(P.nextFetch(need: 0, ranges: have, total: 10_000_000, allowed: 5_000_000) == 1_000_000..<1_500_000, "fill gap")
check(P.nextFetch(need: 1_600_000, ranges: have, total: 10_000_000, allowed: 5_000_000) == 2_000_000..<(2_000_000 + P.chunkBytes), "skip local then chunk")
check(P.nextFetch(need: 2_000_000, ranges: have, total: 10_000_000, allowed: 2_000_000) == nil, "beyond allowed → park")

check(P.nextFetch(need: 2_000_000, ranges: have, total: 10_000_000, allowed: 2_008_000) == nil, "tiny allowance waits")
check(P.nextFetch(need: 2_000_000, ranges: have, total: 10_000_000, allowed: 2_000_000 + P.minFetchBytes) == 2_000_000..<(2_000_000 + P.minFetchBytes), "batch once enough")

check(P.nextFetch(need: 9_990_000, ranges: [], total: 10_000_000, allowed: 10_000_000) == 9_990_000..<10_000_000, "tail ok")
check(P.nextFetch(need: 1_400_000, ranges: have, total: 10_000_000, allowed: 5_000_000) == 1_400_000..<1_500_000, "gap before cached ok")
check(P.nextFetch(need: 0, ranges: [], total: nil, allowed: 0) == 0..<P.probeBytes, "probe when total unknown")

let w = P.jumpWindow(from: 8_000_000, shape: shape)
check(w.lowerBound == 8_000_000 && w.upperBound - w.lowerBound == max(93_000 * 8, 1024 * 1024), "jump window \(w)")
check(P.allowedEnd(for: 8_100_000, horizon: 2_000_000, windows: [w]) == w.upperBound, "window extends allowed")
check(P.allowedEnd(for: 3_000_000, horizon: 2_000_000, windows: [w]) == 2_000_000, "outside window")


func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
var file = [UInt8](repeating: 0, count: 64)
file.replaceSubrange(0..<8, with: be32(28) + Array("ftyp".utf8))
file.replaceSubrange(28..<36, with: be32(706_578) + Array("moov".utf8))
let read: (Int64, Int) -> Data? = { o, n in o + 8 <= 64 ? Data(file[Int(o)..<min(64, Int(o) + n)]) : nil }
check(P.mediaStart(total: 3_000_000, read: read) == 28 + 706_578, "moov-first media start")

var file2 = [UInt8](repeating: 0, count: 64)
file2.replaceSubrange(0..<8, with: be32(24) + Array("ftyp".utf8))
file2.replaceSubrange(24..<32, with: be32(2_000_000) + Array("mdat".utf8))
let read2: (Int64, Int) -> Data? = { o, n in o + 8 <= 64 ? Data(file2[Int(o)..<min(64, Int(o) + n)]) : nil }
check(P.mediaStart(total: 3_000_000, read: read2) == 32, "mdat-first media start")

check(P.mediaStart(total: 3_000_000, read: { _, _ in nil }) == nil, "unknown yet")
// Exact Content-Range start, bounded end, EOF prefix and strict numeric syntax.
check(P.contentRange("bytes 100-199/1000", requested: 100..<200)?.range == 100..<200, "valid 206")
check(P.contentRange("bytes 100-149/150", requested: 100..<200)?.total == 150, "EOF prefix")
for invalid in ["bytes 0-199/1000", "bytes 101-199/1000", "bytes 100-200/1000", "bytes 100-99/1000", "bytes 100-199/*", "bytes 100-199/199", "bytes +100-199/1000", "bytes 100-199/+1000", "bytes 100-199/9223372036854775808", "bytes 100-199/1000, bytes 300-399/1000"] {
    check(P.contentRange(invalid, requested: 100..<200) == nil, "reject malformed \\(invalid)")
}
check(P.contentRange(nil, requested: 0..<100) == nil, "missing range")
check(P.contentRange("bytes 0-0/1", requested: 0..<0) == nil, "empty requested range")
check(P.contentRange("bytes 9223372036854775805-9223372036854775806/9223372036854775807", requested: (Int64.max - 2)..<Int64.max) != nil, "Int64 boundary")

func rejects(_ message: String, _ action: () throws -> Void) {
    do { try action(); check(false, message) } catch {}
}
var exact = try DYResponseBodyBudget(maximum: 10, expected: 10)
try exact.accept(4); try exact.accept(6); try exact.finish()
rejects("extra response byte") { try exact.accept(1) }
var short = try DYResponseBodyBudget(maximum: 10, expected: 10)
try short.accept(9)
rejects("truncated response") { try short.finish() }
var unknown = try DYResponseBodyBudget(maximum: 16)
try unknown.accept(16); try unknown.finish()
rejects("chunked image over limit") { try unknown.accept(1) }
rejects("oversized Content-Length") { _ = try DYResponseBodyBudget(maximum: 16, expected: 17) }
rejects("negative maximum") { _ = try DYResponseBodyBudget(maximum: -1) }
var huge = try DYResponseBodyBudget(maximum: Int64.max)
try huge.accept(Int.max)
rejects("overflow safe") { try huge.accept(1) }
check(P.additionalBytes(5..<25, cached: [0..<10, 20..<30]) == 10, "overlaps charged once")
check(P.fitsCache(0..<100, cached: [0..<100], entryLimit: 100, diskBytes: 200, diskLimit: 200), "overwrite allowed at full budget")
check(!P.fitsCache(100..<101, cached: [0..<100], entryLimit: 100, diskBytes: 0, diskLimit: 10000), "existing ranges consume entry budget")
check(!P.fitsCache(0..<100, cached: [], entryLimit: 100, diskBytes: 200, diskLimit: 200), "other entries consume global budget")
check(P.fitsCache(0..<100, cached: [], entryLimit: 100, diskBytes: 0, diskLimit: 8292), "exact allocation allowance")
check(!P.fitsCache(0..<100, cached: [], entryLimit: 100, diskBytes: 0, diskLimit: 8291), "allocation overhead reserved")
print("stream plan ok")
'''


NETWORK_FIXTURE = r'''
final class FixtureSession: URLSession, @unchecked Sendable {
    override func dataTask(with request: URLRequest) -> URLSessionDataTask {
        FixtureTask(request, session: self)
    }
}
final class FixtureTask: URLSessionDataTask, @unchecked Sendable {
    let input: URLRequest
    let owner: URLSession
    var cancelled = false
    init(_ input: URLRequest, session: URLSession) { self.input = input; owner = session; super.init() }
    override func cancel() { cancelled = true }
    override func resume() {
        guard let url = input.url, let delegate = delegate as? URLSessionDataDelegate else { fatalError("missing delegate") }
        let path = url.path
        if path == "/slow" { return }
        let parts = (input.value(forHTTPHeaderField: "Range") ?? "bytes=0-999").dropFirst(6).split(separator: "-")
        let lower = Int64(parts[0])!, upper = Int64(parts[1])!
        let total = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value.flatMap(Int64.init) ?? 1000
        var payload = Data((lower...upper).map { UInt8($0 % 251) })
        var cr = "bytes \(lower)-\(upper)/\(total)"
        if path == "/wrong-start" { cr = "bytes \(lower + 1)-\(upper + 1)/\(total)" }
        if path == "/wrong-end" { cr = "bytes \(lower)-\(upper + 1)/\(total)" }
        if path == "/prefix" { payload = payload.prefix(50); cr = "bytes \(lower)-\(lower + 49)/\(total)" }
        if path == "/extra" || path == "/chunked-extra" { payload.append(1) }
        if path == "/image-empty" { payload = Data() }
        let status = path.hasPrefix("/image") || path.hasPrefix("/whole") ? (path == "/image404" ? 404 : 200) : 206
        var headers: [String: String] = [:]
        if status == 206 && path != "/missing-range" { headers["Content-Range"] = cr }
        if path == "/encoded" { headers["Content-Encoding"] = "gzip" }
        if path == "/whole-huge" || path == "/image-huge" { headers["Content-Length"] = "10737418240" }
        else if path != "/chunked-extra" && path != "/image-chunked" { headers["Content-Length"] = String(payload.count) }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        var allowed = false
        delegate.urlSession(owner, dataTask: self, didReceive: response) { allowed = $0 == .allow }
        guard allowed else { return }
        if path == "/truncated" { payload.removeLast() }
        delegate.urlSession(owner, dataTask: self, didReceive: payload.prefix(37))
        if !cancelled { delegate.urlSession(owner, dataTask: self, didReceive: payload.dropFirst(37)) }
        delegate.urlSession(owner, task: self, didCompleteWithError: cancelled ? URLError(.cancelled) : nil)
    }
}
'''

NETWORK_MAIN = r'''
let base = CommandLine.arguments[1]
let store = DYStreamStore.shared
let loader = DYStreamLoader()
func entry(_ path: String, total: Int64? = nil) -> DYStreamEntry {
    let e = DYStreamEntry(key: UUID().uuidString, item: DYAweme(id: UUID().uuidString, duration: 10), sources: [URL(string: base + path)!])
    e.total = total
    store.install(e)
    return e
}
func expected(_ range: Range<Int64>) -> Data { Data(range.map { UInt8($0 % 251) }) }
func check(_ value: Bool, _ message: String) { if !value { fatalError(message) } }
func mustFail(_ message: String, _ work: () async throws -> Void) async {
    do { try await work(); fatalError(message) } catch {}
}
let good = entry("/valid")
let result = try await loader.fetch(good, 100..<200)
check(result == expected(100..<200), "206 exact offset delivered")
check(good.read(100, 100) == result && good.ranges == [100..<200], "206 precise sparse write")
for path in ["/wrong-start", "/wrong-end", "/missing-range", "/truncated", "/extra", "/chunked-extra", "/whole", "/whole-huge", "/encoded"] {
    let e = entry(path)
    await mustFail("bad response accepted: " + path) { _ = try await loader.fetch(e, 100..<200) }
    check(e.ranges.isEmpty && !FileManager.default.fileExists(atPath: e.dataURL.path), "bad response polluted disk: " + path)
}
let changed = entry("/valid", total: 999)
await mustFail("changed total accepted") { _ = try await loader.fetch(changed, 100..<200) }
let retry = entry("/truncated")
retry.sources.append(URL(string: base + "/valid")!)
let retried = try await loader.fetch(retry, 100..<200)
check(retried == expected(100..<200), "retry must not redeliver a truncated prefix")
let prefix = entry("/prefix")
let small = try await loader.fetch(prefix, 100..<200)
check(small == expected(100..<150) && prefix.ranges == [100..<150], "declared shorter prefix")

// Real write path, not just a source assertion: duplicate concurrent downloads
// do not inflate covered ranges or consume a second entry allowance.
async let left = loader.fetch(good, 100..<200)
async let right = loader.fetch(good, 100..<200)
let pair = try await (left, right)
check(pair.0 == result && pair.1 == result && DYStreamPlan.covered(good.ranges) == 100, "overlap union accounting")
let cap = DYStreamStore.entryByteLimit
let full = entry("/valid?t=\(cap + 1000)", total: cap + 1000)
FileManager.default.createFile(atPath: full.dataURL.path, contents: nil)
let handle = try FileHandle(forWritingTo: full.dataURL)
try handle.truncate(atOffset: UInt64(cap)); try handle.close()
full.ranges = [0..<cap]
let later = (cap + 100)..<(cap + 200)
let streamed = try await loader.fetch(full, later)
check(streamed == expected(later), "full cache must still feed foreground sink")
check(full.ranges == [0..<cap], "bypass must not record unpersisted bytes")
await mustFail("background must stop at cache budget") { _ = try await loader.fetch(full, later, cacheOnly: true) }

let imageSession = FixtureSession(configuration: .ephemeral)
func imageRequest(_ path: String) -> URLRequest { URLRequest(url: URL(string: base + path)!) }
let (image, _) = try await DYBoundedImageData.data(for: imageRequest("/image"), maxBytes: 1000, session: imageSession)
check(image == expected(0..<1000), "image exact cap")
for path in ["/image", "/image-chunked", "/image-huge", "/image-empty", "/image404"] {
    await mustFail("image bound/status not enforced: " + path) { _ = try await DYBoundedImageData.data(for: imageRequest(path), maxBytes: 999, session: imageSession) }
}
let started = Date()
let cancelled = Task { try await DYBoundedImageData.data(for: imageRequest("/slow"), maxBytes: 10000, session: imageSession) }
try await Task.sleep(for: .milliseconds(80))
cancelled.cancel()
await mustFail("cancelled image delivered") { _ = try await cancelled.value }
check(Date().timeIntervalSince(started) < 3, "cancellation did not unblock promptly")
let oldFile = DYStreamStore.dir.appendingPathComponent("old-image")
try Data(repeating: 1, count: 1001).write(to: oldFile)
check(DYBoundedImageData.cachedData(at: oldFile, maxBytes: 1000) == nil, "oversized disk image")
try Data(repeating: 1, count: 1000).write(to: oldFile)
check(DYBoundedImageData.cachedData(at: oldFile, maxBytes: 1000)?.count == 1000, "bounded disk image")
print("network boundaries ok")
'''


class StreamPlan(unittest.TestCase):
    def test_plan(self):
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d) / "main.swift"
            p.write_text(PLAN + MAIN)
            exe = pathlib.Path(d) / "stream-plan"
            r = subprocess.run(["swiftc", str(p), "-o", str(exe)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            r = subprocess.run([str(exe)], capture_output=True, text=True, timeout=30)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn("stream plan ok", r.stdout)

    def test_network_boundaries(self):
        # Compile the actual delegates, sparse entry, serialized write policy and
        # download method; stub only AVFoundation/UI/telemetry dependencies.
        entry_code = "final class DYStreamEntry:" + STREAM.split("final class DYStreamEntry:", 1)[1].split("\n\nfinal class DYStreamStore:", 1)[0]
        store_code = STREAM[STREAM.index("    static let keepBytes:"):STREAM.index("    func trim()")]
        download = "    private enum DownloadError:" + STREAM.split("    private enum DownloadError:", 1)[1].split("\n}\n", 1)[0]
        chunks = STREAM[STREAM.index("final class DYChunkStream:"):]
        images = (ROOT / "ReTik" / "CachedAsyncImage.swift").read_text().split("final class DYBoundedImageData:", 1)[1]
        source = PLAN + '''
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct DYAweme { var id: String; var duration: Double }
enum DYLiveModel { static func log(_ text: String) {} }
enum DYMedia { static let headers: [String: String] = [:] }
''' + NETWORK_FIXTURE + entry_code + '''
final class DYStreamStore: @unchecked Sendable {
    static let shared = DYStreamStore()
    static let dir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    private let lock = NSLock()
    private var entries: [String: DYStreamEntry] = [:]
    func install(_ e: DYStreamEntry) { lock.lock(); entries[e.key] = e; lock.unlock() }
    func isCurrent(_ id: String) -> Bool { false }
    func finishIfComplete(_ e: DYStreamEntry) {}
    func scheduleTrim() {}
    func noteFetched(_ bytes: Int64) {}
''' + store_code + '''
}
final class DYStreamLoader: @unchecked Sendable {
    let session = FixtureSession(configuration: .ephemeral)
    func track(_ stream: DYChunkStream) {}
    func untrack(_ id: ObjectIdentifier) {}
    func fetch(_ e: DYStreamEntry, _ r: Range<Int64>, cacheOnly: Bool = false) async throws -> Data {
        var output = Data()
        try await download(e, r, cacheOnly: cacheOnly) { output.append($0) }
        return output
    }
''' + download + "\n}\n" + chunks + "\nfinal class DYBoundedImageData:" + images + NETWORK_MAIN

        # iSH's FoundationNetworking event loop can stall real socket callbacks;
        # drive URLSession's delegate protocol deterministically instead.
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d) / "main.swift"
            p.write_text(source)
            exe = pathlib.Path(d) / "boundaries"
            compiled = subprocess.run(["swiftc", "-swift-version", "5", str(p), "-o", str(exe)], capture_output=True, text=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)
            cache_dir = pathlib.Path(d) / "cache"
            cache_dir.mkdir()
            result = subprocess.run([str(exe), "http://fixture.invalid", str(cache_dir)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("network boundaries ok", result.stdout)

    def test_wiring(self):

        self.assertIn('static let scheme = "ddstream"', STREAM)
        self.assertIn("resourceLoader.setDelegate(DYStreamLoader.shared", STREAM)
        self.assertIn("DYStream.asset(id: id, remote: url)", PLAYER)
        self.assertIn("DYStream.asset(for: a, remote: url)", FEED)


        self.assertIn("DYStreamStore.shared.setPlayhead(id,", PLAYER)
        self.assertNotIn("DYStreamStore.shared.setPlayhead(id, t.seconds)", PLAYER)

        self.assertIn("DYStreamStore.shared.activate(id", PLAYER)

        self.assertIn("if DYStream.enabled, DYNetPath.shared.cellular, whole == 0 {", CACHE)

        self.assertIn("func adoptStreamed(", CACHE)

        self.assertIn("knownTotal != total", STREAM)

        import re
        held = False
        for n, line in enumerate(STREAM.splitlines(), 1):
            if "e.lock.lock()" in line and "e.lock.unlock()" not in line:
                held = True
            if held and re.search(r"\.horizon\(e\)|isStarving\(|finishIfComplete\(|logLeave\(", line):
                self.fail(f"line {n}: 持锁时调用会再拿锁的方法: {line.strip()}")
            if "e.lock.unlock()" in line:
                held = False


if __name__ == "__main__":
    unittest.main()
