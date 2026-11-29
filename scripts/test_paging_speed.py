#!/usr/bin/env python3
"""Run pure Swift preference/curve checks and integration wiring checks, without network."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'ReTik/DYPagingSpeed.swift').read_text()

class PagingSpeedTests(unittest.TestCase):
    def test_preference_defaults_and_durations(self):
        enum = SOURCE[SOURCE.index('enum DYPagingSpeed:'):SOURCE.index('struct DYPagingSpeedBridge')]
        code = 'import Foundation\n' + enum + '''
precondition(DYPagingSpeed.resolved("invalid") == .standard)
precondition(DYPagingSpeed.resolved("") == .standard)
precondition(DYPagingSpeed.standard.duration == nil)
precondition(DYPagingSpeed.fast.duration == 0.18)
precondition(DYPagingSpeed.faster.duration == 0.10)
let suite = "paging-test-" + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
precondition(DYPagingSpeed.resolved(defaults.string(forKey: DYPagingSpeed.key) ?? "") == .standard)
defaults.set("faster", forKey: DYPagingSpeed.key)
precondition(DYPagingSpeed.resolved(defaults.string(forKey: DYPagingSpeed.key)!) == .faster)
defaults.set("standard", forKey: DYPagingSpeed.key)
precondition(DYPagingSpeed.resolved(defaults.string(forKey: DYPagingSpeed.key)!) == .standard)
print("paging preference passed")
'''
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'main.swift'; path.write_text(code)
            result = subprocess.run(['swift', str(path)], text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
    def test_swipe_decision(self):
        start = SOURCE.index('enum DYFeedPagingDecision {')
        end = SOURCE.index('private final class DYPagingDisplayTarget', start)
        code = 'import Foundation\ntypealias CGFloat = Double\ntypealias CFTimeInterval = Double\n' + SOURCE[start:end] + '''
typealias D = DYFeedPagingDecision
let h: CGFloat = 669

precondition(D.step(dragged: 60, velocity: 0.45, pageHeight: h) == 1, "快速短甩翻到下一条")
precondition(D.step(dragged: -60, velocity: -0.45, pageHeight: h) == -1, "快速短甩回到上一条")

precondition(D.step(dragged: 60, velocity: 0.05, pageHeight: h) == 0, "慢拖不到 1/4 屏弹回")

precondition(D.step(dragged: 8, velocity: 1.2, pageHeight: h) == 0, "几 pt 的抖动不翻页")

precondition(D.step(dragged: 180, velocity: 0, pageHeight: h) == 1, "慢拖过 1/4 屏翻页")
precondition(D.step(dragged: -180, velocity: 0, pageHeight: h) == -1, "慢拖过 1/4 屏回上一条")

precondition(D.step(dragged: 200, velocity: -0.8, pageHeight: h) == 0, "拖过 1/4 屏后往回甩撤回")


precondition(D.effectiveVelocity(release: 0.2, recent: 0.9) == 0.9, "瞬时速度偏低时用最近平均速度")
precondition(D.effectiveVelocity(release: 0, recent: 0.9) == 0.9, "抬手那帧读数为 0 时用最近平均速度")
precondition(D.effectiveVelocity(release: 0.9, recent: 0.3) == 0.9, "瞬时速度更大时用瞬时速度")
precondition(D.effectiveVelocity(release: -0.5, recent: 0.9) == -0.5, "抬手时明确往回甩，信瞬时速度")
precondition(D.effectiveVelocity(release: -0.05, recent: 0.9) == 0.9, "反向的小抖动不算往回甩")
precondition(D.effectiveVelocity(release: 0.3, recent: nil) == 0.3, "没有采样时用瞬时速度")


let moving: [(t: CFTimeInterval, y: CGFloat)] = [(0.000, 0), (0.020, 10), (0.045, 30), (0.070, 50), (0.100, 80), (0.130, 102)]
precondition(abs(D.recentVelocity(moving)! - 72.0 / 85.0) < 0.001, "窗口平均速度")

let held: [(t: CFTimeInterval, y: CGFloat)] = [(0.000, 0), (0.050, 120), (0.250, 120)]
precondition(D.recentVelocity(held)! == 0, "停住再抬手速度为 0")

let quick: [(t: CFTimeInterval, y: CGFloat)] = [(0.000, 0), (0.030, 20), (0.050, 50)]
precondition(abs(D.recentVelocity(quick)! - 1.0) < 0.001, "短于窗口的拖动从起点算")
precondition(D.recentVelocity([(0, 0)]) == nil, "只有一个采样没有速度")
precondition(D.recentVelocity([(0, 0), (0.002, 5)]) == nil, "时间太短不算速度")
print("paging decision passed")
'''
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'main.swift'; path.write_text(code)
            result = subprocess.run(['swift', str(path)], text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('paging decision passed', result.stdout)
    def test_drag_measured_from_interrupted_target(self):

        self.assertIn('dragBaseID = targetID ?? currentID()', SOURCE)
        self.assertLess(SOURCE.index('dragBaseID = targetID ?? currentID()'), SOURCE.index('stop()\n        dragStartY'))
        self.assertIn('let dragged = scrollView.contentOffset.y - startY', SOURCE)
        self.assertNotIn('abs(velocity.y) > 0.6', SOURCE)
    def test_scope_and_standard_path(self):
        feed = (ROOT / 'ReTik/DouyinFeedView.swift').read_text()
        extras = (ROOT / 'ReTik/DouyinExtras.swift').read_text()
        live = (ROOT / 'ReTik/DouyinLiveRoom.swift').read_text()
        pager = (ROOT / 'ReTik/DYFeedPager.swift').read_text()

        self.assertEqual(pager.count('.background(DYPagingSpeedBridge('), 1)
        self.assertNotIn('DYPagingSpeedBridge', feed)
        self.assertEqual(feed.count('DYFeedPager('), 2)
        self.assertNotIn('ScrollView(.vertical) {\n                    LazyVStack(spacing: 0) {\n                        ForEach(feed.items)', feed)
        self.assertEqual(extras.count('.background(DYPagingSpeedBridge('), 2)
        self.assertNotIn('DYPagingSpeedBridge', live)
        self.assertIn('guard let duration else { detach(); return }', SOURCE)
        self.assertIn('reduceMotion ? nil', SOURCE)

        self.assertIn('static let fixedSpeed: DYPagingSpeed = .faster', SOURCE)
        self.assertNotIn('DYPagingSpeedPicker', SOURCE + feed)
        self.assertNotIn('UIScrollView.appearance', SOURCE)
        self.assertIn('private weak var original', SOURCE)
        self.assertIn('forwardingTarget(for', SOURCE)

if __name__ == '__main__': unittest.main()
