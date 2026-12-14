#!/usr/bin/env python3
"""概念模式藏时间 / 信号只针对 Duo 外屏播放时；直板机、Duo 内屏不藏；沉浸模式照旧藏。不联网、不编译。"""
from pathlib import Path
import sys
feed = (Path(__file__).resolve().parents[1] / "DouDuo" / "DouyinFeedView.swift").read_text()
ok = all([
    "return DYImmersiveState.shared.on || (DYDuoMetrics.isDuoHardware && hingeClosed)" in feed,
    ".onChange(of: statusBarHidden, initial: true)" in feed,
    "!DYPlaybackVisibility.shared.paused && DYDuoMetrics.isDuoHardware && hingeClosed" in feed,
    "statusBar.concept = raw == DDChromeMode.conceptRail.rawValue" not in (Path(__file__).resolve().parents[1] / "DouDuo" / "DouDuoApp.swift").read_text(),
    "guard tab != .live, !DYPlaybackVisibility.shared.paused else { return false }" in feed,
])
print(("PASS" if ok else "FAIL") + " 概念模式只在 Duo 外屏播放时藏时间")
sys.exit(0 if ok else 1)
