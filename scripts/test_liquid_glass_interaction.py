#!/usr/bin/env python3
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

def read(name):
    return (ROOT / "ReTik" / name).read_text()

def check(condition, message):
    if not condition:
        raise SystemExit(f"FAIL {message}")
    print(f"PASS {message}")

glass = read("DYLiquidGlassInteraction.swift")
nav = read("DYNavigationDock.swift")
settings = read("DYSettingsScreen.swift")
forward = read("DouyinForwardPanel.swift")
chat = read("DYNativeChatView.swift")
composer = read("DYChatComposer.swift")

check("struct LiquidGlassInteractiveButtonStyle: ButtonStyle" in glass, "reusable button style exists")
check("accessibilityReduceMotion" in glass and "transaction.disablesAnimations = true" in glass, "reduce motion disables motion")
check("Animation.spring" in glass and "configuration.isPressed" in glass, "pressed feedback uses spring")
check("ContentTransition?" in glass and "matchedGeometryEffect" not in glass and "phaseAnimator" not in glass, "caller supplied geometry and phase remain untouched")
check("LiquidGlassInteractiveButtonStyle(isSelected: isClean)" in nav, "navigation state uses selected feedback")
check("LiquidGlassInteractiveButtonStyle" in settings and "LiquidGlassInteractiveButtonStyle" in forward, "settings and forward controls use shared style")
check(("generation += 1" in chat or "generation &+= 1" in chat) and "generation == requestedGeneration" in chat, "chat async writes carry generation guard")
check("activeBridge === requestedBridge" in chat, "chat writes carry bridge guard")
check(".contentShape(.rect)" in composer and ".allowsHitTesting(false)" in composer, "composer hit areas remain explicit")
check(".buttonStyle(.plain)" in composer, "composer keeps existing button style")
print("Liquid Glass interaction and chat regression checks passed")
