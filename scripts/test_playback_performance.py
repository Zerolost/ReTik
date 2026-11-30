#!/usr/bin/env python3
"""Static guardrails for playback/preload/paging hot paths.

These checks are intentionally source-level: the iOS AVFoundation/UIKit path is
not available in the shell, but the pure policy tests still compile separately.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
player = (ROOT / "ReTik/ShortVideoPlayer.swift").read_text()
feed = (ROOT / "ReTik/DouyinFeedView.swift").read_text()
paging = (ROOT / "ReTik/DYPagingSpeed.swift").read_text()
fails = []

def check(condition, message):
    print(("PASS " if condition else "FAIL ") + message)
    if not condition:
        fails.append(message)

policy = player[player.index("enum DYPlaybackWarmPolicy {"):player.index("\nenum DDPlaybackPauseReason", player.index("enum DYPlaybackWarmPolicy {"))]
preloader = feed[feed.index("final class DYPreloader {"):feed.index("@MainActor\nfinal class DYFeedModel", feed.index("final class DYPreloader {"))]
observers = player[player.index("    private func attachObservers(_ p: AVPlayer)"):player.index("    private func teardownPlayerOnly()", player.index("    private func attachObservers(_ p: AVPlayer)"))]
tick = paging[paging.index("    func tick(_ displayLink: CADisplayLink)"):paging.index("    @MainActor\n    func animateAdvance", paging.index("    func tick(_ displayLink: CADisplayLink)"))]

check("static let playbackClockInterval: TimeInterval = 0.25" in policy,
      "visible playback clock cadence remains 250ms")
check("guard playbackIsActive, let p, observedPlayer === p, player === p," in observers,
      "off-screen and replaced players do no per-tick UI work")
check(observers.index("p.currentItem === observedItem") < observers.index("current = pos"),
      "stale callback identity is checked before all clock/UI writes")
check("@State private var playbackReports = DYPlaybackReportState()" in player
      and "@State private var lastTick" not in player
      and "@State private var lastReportedStreamPlayhead" not in player,
      "nonvisual report bookkeeping no longer invalidates the whole page at 4Hz")
check("} else if preparedPlayer == nil {" in player,
      "off-screen pooled pages cannot bypass the preloader with their own AVPlayer")
check("force: true)" in player[player.index(".onDisappear {"):player.index(".onReceive(NotificationCenter.default.publisher")],
      "handoff position is flushed accurately before release")
check("reportPlaybackWaiting(waiting)" in observers and "DYVideoCache.shared.reportPlaybackWaiting(waiting)" not in observers,
      "waiting telemetry is edge-triggered instead of spawning a Task per tick")
check("noteNowPlaying(pos)" in observers and "DDNowPlaying.note(id, pos, owner: playbackID)" not in observers,
      "AVPlayer NowPlaying handoff writes use the one-second gate")
check("DYPlaybackWarmPolicy.shouldReportPlayhead" in player[player.index("private func noteNowPlaying"):player.index("private func reportStreamPlayhead")],
      "NowPlaying note has an explicit playhead throttle")
check("DYPlaybackWarmPolicy.shouldReportWaiting" in player[player.index("private func reportPlaybackWaiting"):player.index("private func reportStreamPlayhead")],
      "waiting state is reported only when it changes")

check("private struct Request: Equatable" in preloader,
      "preloader has an update request fingerprint")
check("guard request != lastRequest else { return }" in preloader
      and preloader.index("guard request != lastRequest") < preloader.index("for candidate in candidates"),
      "duplicate feed updates return before AVPlayer/image task work")
check("let nearby = Array(items[index...hi])" in preloader and "last = (nearby, 0, localOnly)" in preloader,
      "fingerprint comparison and retained retry snapshot are bounded by the warm window")
check("thermal: th.rawValue, ahead: ahead" in preloader and "local: DYVideoCache.localURL($0.id)" in preloader,
      "thermal, policy and local-cache changes invalidate the preload fingerprint")
check("lastRequest = nil\n                DispatchQueue.main.async" in preloader,
      "failed giveBack invalidates dedup so a replacement is still prepared")
check("coverURLs[a.id] != url" in preloader and "for task in coverTasks.values { task.cancel() }" in preloader,
      "cover tasks are deduplicated and cleared with the preloader")
check("static let maximumRemoteWarmPlayers = 1" in policy and "remoteWarmPlayers += 1" in preloader,
      "remote warm player count stays explicitly bounded")
check("prerolledID != id" in preloader and "player.preroll(atRate: 1)" in preloader,
      "only the immediate next player is prerolled once")

check("private var attachScheduled = false" in paging,
      "paging bridge coalesces deferred attach work")
check("targetIDsSnapshot[index] == targetID" in tick and "ids().firstIndex(of: targetID)" not in tick,
      "paging display ticks use the captured index without list scans/copies")
check("view.didSettle =" in paging[:paging.index("    func updateUIView")],
      "settle callback is installed once when the bridge view is made")
check("view.ids = ids\n            view.listChanged()" in paging,
      "paging list storage is assigned only when IDs change")

sys.exit(1 if fails else 0)
