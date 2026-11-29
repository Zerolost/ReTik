#!/usr/bin/env python3
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "ReTik/ShortVideoPlayer.swift"


def main() -> None:
    source = SOURCE.read_text()
    start = source.index("enum DYPlaybackWarmPolicy {")
    end = source.index("\nenum DDPlaybackPauseReason", start)
    policy = source[start:end]
    harness = '''
precondition(DYPlaybackWarmPolicy.warmPlayerLimit(configuredAhead: 3, maximumTotalPlayers: 3) == 2)
precondition(DYPlaybackWarmPolicy.warmPlayerLimit(configuredAhead: 3, maximumTotalPlayers: 1) == 0)
precondition(DYPlaybackWarmPolicy.warmPlayerLimit(configuredAhead: -1, maximumTotalPlayers: 4) == 0)
precondition(DYPlaybackWarmPolicy.shouldWarmRemote(isImmediateNext: true, remoteWarmPlayers: 0))
precondition(!DYPlaybackWarmPolicy.shouldWarmRemote(isImmediateNext: false, remoteWarmPlayers: 0))
precondition(!DYPlaybackWarmPolicy.shouldWarmRemote(isImmediateNext: true, remoteWarmPlayers: 1))
precondition(DYPlaybackWarmPolicy.forwardBufferSeconds(isImmediateNext: true) == 2)
precondition(DYPlaybackWarmPolicy.forwardBufferSeconds(isImmediateNext: false) == 0)
precondition(DYPlaybackWarmPolicy.shouldReportPlayhead(seconds: 1, lastReported: nil))
precondition(!DYPlaybackWarmPolicy.shouldReportPlayhead(seconds: 1.5, lastReported: 1))
precondition(DYPlaybackWarmPolicy.shouldReportPlayhead(seconds: 2, lastReported: 1))
precondition(DYPlaybackWarmPolicy.shouldReportPlayhead(seconds: 1.2, lastReported: 2))
precondition(DYPlaybackWarmPolicy.shouldReportPlayhead(seconds: 10, lastReported: 1, force: true))
precondition(!DYPlaybackWarmPolicy.shouldReportPlayhead(seconds: .nan, lastReported: nil))
precondition(!DYPlaybackWarmPolicy.shouldReportPlayhead(seconds: -1, lastReported: nil))
precondition(DYPlaybackWarmPolicy.shouldReportWaiting(true, lastReported: nil))
precondition(!DYPlaybackWarmPolicy.shouldReportWaiting(true, lastReported: true))
precondition(DYPlaybackWarmPolicy.shouldReportWaiting(false, lastReported: true))
print("playback policy ok")
'''
    with tempfile.TemporaryDirectory(prefix="retik-playback-policy-") as tmp:
        path = Path(tmp) / "main.swift"
        binary = Path(tmp) / "playback-policy"
        path.write_text("import Foundation\n" + policy + harness)
        subprocess.run(["swiftc", str(path), "-o", str(binary)], check=True)
        result = subprocess.run([str(binary)], check=True, capture_output=True, text=True)
        if "playback policy ok" not in result.stdout:
            raise RuntimeError(result.stdout)
        print(result.stdout.strip())


if __name__ == "__main__":
    main()
