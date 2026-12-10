#!/usr/bin/env python3
"""画中画跟「自动连播」设置走（B256）：
- 自动连播关：小窗里本条循环；
- 自动连播开：播完切下一条，小窗开着时先把系统画中画窗口交给下一条的画面层，画面跟着切（不再固定循环）。
"""
from pathlib import Path
import re, sys

root = Path(__file__).resolve().parents[1]
src = (root / "DouDuo/ShortVideoPlayer.swift").read_text()
pip = (root / "DouDuo/DYAutoPiP.swift").read_text()
ctl = (root / "DouDuo/DYPictureInPicture.swift").read_text()
fail = 0
def check(ok, msg):
    global fail
    print(("PASS " if ok else "FAIL ") + msg); fail += 0 if ok else 1

body = re.search(r"static func handsOffWindowOnEnd\(autoNext: Bool, pictureInPictureWindowOpen: Bool\) -> Bool \{\s*([^}]*)\}", pip)
check(body is not None and body.group(1).strip() == "autoNext && pictureInPictureWindowOpen", "只有自动连播开 + 小窗开着才交窗口")
check("advancesOnEnd" not in pip and "advancesOnEnd" not in src, "去掉「小窗开着一律循环」的旧规则")
check("var windowOpen: Bool { active || starting }" in ctl, "小窗正在打开也算开着")

end_block = src.split("AVPlayerItem.didPlayToEndTimeNotification", 1)[1].split("单条循环", 1)[0]
check("if let onEnded = pageLife.onEnded {" in end_block and "pictureInPicture.handOffWindow()" in end_block
      and end_block.index("handOffWindow()") < end_block.index("onEnded()"), "AVPlayer 播完：自动连播开就切，切之前先交小窗")
bg = src.split("seamAudio.onBackgroundEnded = {", 1)[1].split("\n        }\n", 1)[0]
check("if let onEnded = pageLife.onEnded {" in bg and "pictureInPicture.handOffWindow()" in bg
      and bg.index("handOffWindow()") < bg.index("onEnded()"), "后台音频播完：同上")
check("seamAudio.loopToZero" in bg, "自动连播关：后台仍本条循环")

check("pictureInPicture.adoptHandedOffWindow()" in src.split(".onChange(of: isActive) { _, active in\n            playbackIsActive = active", 1)[1][:400],
      "下一条成为当前条时接住小窗")
adopt = ctl.split("func adoptHandedOffWindow() -> Bool {", 1)[1].split("\n    }\n", 1)[0]
# 真机复测（B256）：换内容源到下一条自己的画面层 = 黑屏（非当前条透明、后台不重绘）→ 小窗留在原来那块层上，只换播放器
check("host.playerLayer.player = mine" in adopt and adopt.index("host.playerLayer.player = mine") < adopt.index("contentSource"),
      "接窗 = 小窗留在原画面层，只把播放器换成下一条的（换内容源只作兜底）")
check("?.detached ?? layer.player" in adopt, "后台摘掉的播放器也能接上")
check("uiView !== DYPiPHandoff.host" in src, "小窗借用的画面层不被原来那页抢回去")
check("static func release()" in ctl and "h.window != nil" in ctl, "小窗结束后原画面层挂回自己的播放器（还在界面上才挂）")
check(re.search(r"static let timeout: Duration = \.seconds\(\d\)", ctl) is not None and "c.stopPictureInPicture()" in ctl,
      "没人接（图文 / VLC / 还在加载）就关小窗，不停在旧画面")
park = ctl.split("func handOffWindow() -> Bool {", 1)[1].split("\n    }\n", 1)[0]
check("stopPictureInPicture" not in park and "c.delegate = nil" in park, "交出去时不关窗，旧页不再收回调")
print(f"checks failed={fail}")
sys.exit(1 if fail else 0)
