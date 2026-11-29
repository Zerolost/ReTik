#!/usr/bin/env python3
"""我的关注选择器的竖向列表尺寸；关注开播只走直播页「我的关注」一处入口：直播页不挂头像条，关注页不挂直播头像。

Run: python3 scripts/test_follow_live_strip.py -v
不联网、不开模拟器。
"""
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIVE = (ROOT / "ReTik/DouyinLiveRoom.swift").read_text()
EXTRAS = (ROOT / "ReTik/DouyinExtras.swift").read_text()
START = "// MARK: - follow-live-sheet-layout\n"
END = "// MARK: - follow-live-sheet-layout-end\n"

HARNESS = r'''
var failures: [String] = []
func check(_ condition: Bool, _ message: String) {
    if !condition { failures.append(message) }
}

check(DYFollowLiveSheetLayout.minimumTap == 44, "minimum tap target")
check(DYFollowLiveSheetLayout.ringWidth == 2, "thin live ring")
check(DYFollowLiveSheetLayout.avatarSide(regularWidth: false) == 56, "compact avatar")
check(DYFollowLiveSheetLayout.avatarSide(regularWidth: true) == 64, "expanded avatar")
check(DYFollowLiveSheetLayout.rowSpacing(regularWidth: true) > DYFollowLiveSheetLayout.rowSpacing(regularWidth: false), "expanded rows have more space")
check(DYFollowLiveSheetLayout.contentMaxWidth(regularWidth: true) == 520, "expanded list has a maximum width")
check(DYFollowLiveSheetLayout.contentMaxWidth(regularWidth: false) == .infinity, "compact list uses the available width")

let one = DYFollowLiveSheetLayout.sheetHeight(rowCount: 1, regularWidth: false, showsMessage: false)
let three = DYFollowLiveSheetLayout.sheetHeight(rowCount: 3, regularWidth: false, showsMessage: false)
let many = DYFollowLiveSheetLayout.sheetHeight(rowCount: 40, regularWidth: false, showsMessage: false)
let expandedMany = DYFollowLiveSheetLayout.sheetHeight(rowCount: 40, regularWidth: true, showsMessage: false)
let cap = DYFollowLiveSheetLayout.maximumSheetHeight(regularWidth: false)
check(one < three, "a few rows stay shorter than three rows")
check(three < cap, "three rows do not fill the compact cap")
check(many == cap, "many rows stop at the compact cap")
check(expandedMany == DYFollowLiveSheetLayout.maximumSheetHeight(regularWidth: true), "many expanded rows stop at the expanded cap")
check(one < DYFollowLiveSheetLayout.maximumSheetHeight(regularWidth: false), "one row does not use the full cap")
check(DYFollowLiveSheetLayout.sheetHeight(rowCount: 2, regularWidth: false, showsMessage: true) > DYFollowLiveSheetLayout.sheetHeight(rowCount: 2, regularWidth: false, showsMessage: false), "a selection message adds height")

if failures.isEmpty {
    print("DYFollowLiveSheetLayout passed")
} else {
    for failure in failures { print("FAIL \(failure)") }
    exit(1)
}
'''


class FollowLivePickerTests(unittest.TestCase):
    def test_category_and_follow_controls_share_top_row(self):
        dock = LIVE.split("private var discoverBar", 1)[1].split("private var discoverPanel", 1)[0]
        self.assertIn("followLiveButton", dock)
        self.assertIn("Spacer", dock)
        self.assertIn("live.discover", dock)
        self.assertIn('accessibilityIdentifier("live.follow")', LIVE)
        self.assertIn("followAnimation", LIVE)
        self.assertIn("gameZoneGrid", LIVE)
        self.assertNotIn("DYFollowLiveStrip", LIVE)

    def test_live_discovery_has_one_followed_entry(self):
        feed = LIVE.split("struct DYLiveFeed", 1)[1].split("private struct DYLiveRoomPage", 1)[0]
        self.assertNotIn("DYFollowLiveStrip", LIVE)
        self.assertNotIn("DYFollowLiveStrip", EXTRAS)
        self.assertIn('位正在直播', feed)
        self.assertIn("followStripExpanded", feed)
        self.assertIn('accessibilityIdentifier("live.follow.strip")', LIVE)
        self.assertIn('accessibilityIdentifier("live.category.game.zones")', LIVE)
        self.assertNotIn('Label("我的关注"', feed)
        self.assertNotIn('Label("关注直播"', feed)
        self.assertIn("struct DYFollowFeed", EXTRAS)

    def test_follow_feed_has_no_live_row(self):
        """"""
        follow = EXTRAS.split("struct DYFollowFeed", 1)[1]
        follow = follow.split("\nstruct ", 1)[0]
        for banned in ("liveRow", "loadLiveNow", "followLiveResult", "DYFollowLiveStrip", 'Text("直播中")', "onLive"):
            self.assertNotIn(banned, follow, f"关注页不应出现 {banned}")


if __name__ == "__main__":
    unittest.main()
