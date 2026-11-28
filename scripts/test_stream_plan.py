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
print("stream plan ok")
'''


class StreamPlan(unittest.TestCase):
    def test_plan(self):
        with tempfile.TemporaryDirectory() as d:
            p = pathlib.Path(d) / "main.swift"
            p.write_text(PLAN + MAIN)
            r = subprocess.run(["swift", str(p)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn("stream plan ok", r.stdout)

    def test_wiring(self):

        self.assertIn('static let scheme = "ddstream"', STREAM)
        self.assertIn("resourceLoader.setDelegate(DYStreamLoader.shared", STREAM)
        self.assertIn("DYStream.asset(id: id, remote: url)", PLAYER)
        self.assertIn("DYStream.asset(for: a, remote: url)", FEED)


        self.assertIn("if now.isFinite { DYStreamStore.shared.setPlayhead(id, now) }", PLAYER)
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
