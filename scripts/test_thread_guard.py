#!/usr/bin/env python3
"""卡死防护的接线检查。只读源码，不跑设备。"""
from pathlib import Path
import re
ROOT = Path(__file__).resolve().parents[1]
VLC = (ROOT / "ReTik/VLCPlayerBridge.swift").read_text()
WARM = (ROOT / "ReTik/DYFeedLiveWarm.swift").read_text()
PROBE = (ROOT / "ReTik/DYSwipeProbe.swift").read_text()
FEED = (ROOT / "ReTik/DouyinFeedView.swift").read_text()


src = "\n".join(l for p in (ROOT / "ReTik").glob("*.swift") for l in p.read_text().splitlines() if not l.strip().startswith("//"))
assert len(re.findall(r"VLCMediaPlayer\(options:", src)) == 0, "不许再用 VLCMediaPlayer(options:)（每个都带一套 libVLC）"
assert src.count("VLCMediaPlayer(") == src.count("VLCMediaPlayer(library: VLCPlayerCensus.library("), "VLC 播放器必须走共享实例"
assert "if let shared { return shared }" in VLC

assert VLC.count("VLCPlayerCensus.releaseStarted()") == 2 and VLC.count("VLCPlayerCensus.releaseFinished()") == 2
for start, end in [(m.start(), VLC.index("}", VLC.index("releaseFinished()", m.start()))) for m in re.finditer(r"VLCPlayerCensus\.releaseStarted\(\)", VLC)]:
    block = VLC[start:end]
    assert "release.player = nil" in block and block.index("release.player = nil") < block.index("releaseFinished()"), "析构完成后才销账"

assert "VLCPlayerCensus.releaseBacklog < 2 && !DYThreadGuard.pressured" in WARM

g = PROBE[PROBE.index("enum DYThreadGuard"):PROBE.index("enum DYMemoryProbe")]
assert "static let limit = 300" in g and "mach_port_deallocate" in g and "vm_deallocate" in g

t = FEED[FEED.index("let threads = DYThreadGuard.sample()"):]
t = t[:t.index("DYFeedLiveWarm.shared.release(reason: \"threads\")") + 60]
assert "线程=%d vlc建=%d vlc释放中=%d" in t and "preloader.clear()" in t and "if DYThreadGuard.pressured" in t
print("OK thread guard: shared libVLC, release census, warm gating, 30s sampling + valve")


d = VLC[VLC.index("    deinit {"):]
d = d[:d.index("DispatchQueue.global(qos: .utility).async")]
assert "activePlayer.suspendAcceptance()" in d and d.index("activePlayer.suspendAcceptance()") < d.index("release.player = player"), "deinit 必须先清 activePlayer"
print("OK deinit drops activePlayer before background release")
