#!/usr/bin/env python3
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "ReTik/DouyinExtras.swift"
TEXT = SOURCE.read_text()


def block(source, marker):
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


class HomeLiquidGlassTests(unittest.TestCase):
    def setUp(self):
        self.picker = block(TEXT, "private struct DYLiquidGlassSegmentedPicker")
        self.mine = block(TEXT, "struct DYMineScreen: View")

    def test_picker_is_generic_and_reusable(self):
        self.assertIn("<Option: Identifiable>", self.picker)
        self.assertIn("@Binding private var selection: Option", self.picker)
        self.assertIn("title: @escaping (Option) -> String", self.picker)
        self.assertIn("icon: @escaping (Option) -> String?", self.picker)
        self.assertIn("onSelectionChanged: ((Option) -> Void)?", self.picker)
        self.assertIn("ForEach(options)", self.picker)

    def test_each_row_has_only_base_and_selected_glass(self):
        self.assertEqual(self.picker.count(".glassEffect("), 2)
        self.assertIn("glassEffect(.regular, in: .capsule)", self.picker)
        self.assertIn("glassEffect(.regular.interactive(), in: .capsule)", self.picker)
        self.assertNotIn("Color.primary.opacity(0.06)", self.picker)

    def test_selection_animation_and_low_cost_interaction_are_present(self):
        for token in ("matchedGeometryEffect", "Button { choose(option) }", "horizontalStretch",
                      ".scaleEffect(x: 1 + horizontalStretch", ".spring(response:", "reduceMotion"):
            self.assertIn(token, self.picker)
        self.assertIn("withAnimation(selectionAnimation)", self.picker)
        self.assertIn("guard !reduceMotion else { return }", self.picker)
        self.assertNotIn("GeometryReader", self.picker)
        self.assertNotIn("PreferenceKey", self.picker)
        self.assertNotIn("onPreferenceChange", self.picker)
        self.assertNotIn("DragGesture", self.picker)
        self.assertNotIn("scrubCenter", self.picker)

    def test_home_rows_and_accessibility_identifiers_are_preserved(self):
        self.assertIn("DYLiquidGlassSegmentedPicker(options: DYListKind.allCases", self.mine)
        self.assertIn("DYLiquidGlassSegmentedPicker(options: DYCollectSub.allCases", self.mine)
        for token in ("douyin.mine.\\($0.rawValue)", "douyin.mine.collect.\\($0.rawValue)",
                      'accessibilityLabel(title(option))', ".accessibilityAddTraits"):
            self.assertIn(token, TEXT)

    def test_home_section_does_not_force_opaque_background(self):
        self.assertIn(".background(Color.clear.ignoresSafeArea())", self.mine)
        self.assertNotIn(".background(Color.ddBackground.ignoresSafeArea())", self.mine)


if __name__ == "__main__":
    unittest.main()
