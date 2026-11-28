#!/usr/bin/env python3
"""Cache download order: next video first, long videos never block the next one (1.5.2)."""
import subprocess, tempfile, unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CACHE = (ROOT / "ReTik/DouyinVideoCache.swift").read_text()


def extract(src, start):
    i = src.index(start)
    depth, j, opened = 0, i, False
    while True:
        c = src[j]
        if c == "{": depth += 1; opened = True
        elif c == "}": depth -= 1
        j += 1
        if opened and depth == 0: return src[i:j]


class CacheOrderTests(unittest.TestCase):
    def test_plan(self):
        plan = extract(CACHE, "    nonisolated static func plan(current: DYAweme, ahead: [DYAweme]) -> [String]")
        plan = plan.replace("nonisolated static func", "func")
        harness = r'''
import Foundation
struct DYAweme { let id: String; var duration: Double; var images: [String] = []; var play: String? = "u" }
let maxDuration: Double = 1800
let longThreshold: Double = 600
let blockingDuration: Double = 90
''' + plan + r'''
func v(_ id: String, _ d: Double) -> DYAweme { DYAweme(id: id, duration: d) }
let assumeBitsPerSecond: Double = 2_500_000
let sizeCap: Double = 250 * 1024 * 1024
func localURL(_ id: String) -> URL? { nil }

var p = plan(current: v("cur", 900), ahead: [v("next", 30), v("after", 45)])
precondition(p == ["next", "after"], "\(p)")

p = plan(current: v("cur", 480), ahead: [v("next", 30), v("after", 45)])
precondition(p == ["next", "after", "cur"], "\(p)")

p = plan(current: v("cur", 20), ahead: [v("next", 300), v("after", 40)])
precondition(p == ["cur", "after", "next"], "\(p)")

p = plan(current: v("cur", 20), ahead: [v("next", 30), v("after", 40)])
precondition(p == ["cur", "next", "after"], "\(p)")

p = plan(current: v("cur", 2000), ahead: [DYAweme(id: "img", duration: 0, images: ["x"], play: nil), v("after", 1900)])
precondition(p.isEmpty, "\(p)")

p = plan(current: v("cur", 60), ahead: [v("next", 60)])
precondition(p.contains("next"), "\(p)")
print("PASS cache order: long current never downloaded (no bandwidth fight); next cached; >30min and oversize skipped")
'''
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "Plan.swift"; f.write_text(harness)
            r = subprocess.run(["swift", str(f)], text=True, capture_output=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        print(r.stdout.strip())

    def test_net_policy(self):
        """"""
        src = (ROOT / "ReTik/DYStreamCache.swift").read_text()
        a = src.index("enum DYNetPolicy {"); b = src.index("    static var current: Plan {", a)
        fn = src[a:b] + "}\n"
        harness = "import Foundation\n" + fn + r'''
typealias P = DYNetPolicy.Plan
func plan(_ cell: Bool, _ wifiSaver: Bool, _ cellSaver: Bool, _ n: Int, streaming: Bool = true) -> P {
    DYNetPolicy.plan(cellular: cell, wifiSaver: wifiSaver, cellSaver: cellSaver, streaming: streaming, limit: n)
}

precondition(plan(false, false, true, 10) == P(lowQuality: false, preload: 10, whole: 10))
precondition(plan(false, false, true, 5) == P(lowQuality: false, preload: 5, whole: 5))

precondition(plan(false, true, true, 10) == P(lowQuality: false, preload: 10, whole: 0))

precondition(plan(true, false, true, 10) == P(lowQuality: true, preload: 1, whole: 0))

precondition(plan(true, false, false, 10) == P(lowQuality: false, preload: 2, whole: 2))
precondition(plan(true, true, false, 1) == P(lowQuality: false, preload: 2, whole: 2), "蜂窝不看预缓存数量")

precondition(plan(false, false, true, 50).preload == 10 && plan(false, false, true, 0).preload == 1)

precondition(plan(true, false, true, 5, streaming: false) == P(lowQuality: false, preload: 5, whole: 5))
print("PASS net policy: wifi/cellular saver x network")
'''
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "NP.swift"; f.write_text(harness)
            r = subprocess.run(["swift", str(f)], text=True, capture_output=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        print(r.stdout.strip())
        cache = CACHE
        self.assertIn("let whole = DYNetPolicy.current.whole", cache)
        self.assertIn("let follow = Array(rest.prefix(whole))", cache)
        self.assertIn("DYNetPolicy.current.preload", (ROOT / "ReTik/DouyinFeedView.swift").read_text())

    def test_telemetry_is_release(self):
        tel = (ROOT / "ReTik/DYPlaybackTelemetry.swift").read_text()
        self.assertNotIn("#if DEBUG", tel)
        self.assertIn("DYLiveModel.log(\"DDSTALL", tel)
        self.assertIn("DYLiveModel.log(\"DDSTARTUP", tel)
        player = (ROOT / "ReTik/ShortVideoPlayer.swift").read_text()
        self.assertEqual(player.count("telemetry.begin("), 2)
        self.assertGreaterEqual(player.count("telemetry.end()"), 2)


if __name__ == "__main__":
    unittest.main()
