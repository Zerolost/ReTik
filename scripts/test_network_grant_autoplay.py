#!/usr/bin/env python3
"""Regression guard for retrying an initial video after network permission."""
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = (root / "ReTik/ShortVideoPlayer.swift").read_text()
checks = {
    "foreground activation retries an unready active page": "resumeAfterBackground()\n            retryInitialPlaybackAfterNetworkGrant()" in source,
    "offline-to-online path changes retry playback": "if !offline { retryInitialPlaybackAfterNetworkGrant() }" in source,
    "retry is limited to an active auto-playing page": "guard isActive, canControlPlayback, !userPaused, !firstFrame, vlc == nil" in source,
    "retry targets a player without a ready item": "guard let status = p.currentItem?.status, status == .failed || status == .unknown else { return }" in source,
    "retry preserves the player identity and resume time": "player === p" in source and "if now.isFinite, now > 1 { current = now }" in source,
    "retry rebuilds the existing playback lifecycle": "DYLiveModel.log(\"DDNET first-frame retry" in source and "            rebuild()\n        }\n    }\n\n\n    private var rebuildResumePosition" in source,
}
for name, passed in checks.items():
    print(("PASS " if passed else "FAIL ") + name)
raise SystemExit(0 if all(checks.values()) else 1)
