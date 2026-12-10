#!/usr/bin/env python3
"""画中画小窗开着时播完不切下一条：小窗绑定的是本页画面层，切走会画面、声音、当前条对不上。"""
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

body = re.search(r"static func advancesOnEnd\(pictureInPictureWindowOpen: Bool\) -> Bool \{\s*([^}]*)\}", pip)
check(body is not None and body.group(1).strip() == "!pictureInPictureWindowOpen", "小窗开着时不交给自动连播")
check("var windowOpen: Bool { active || starting }" in ctl, "小窗正在打开也算开着")
gate = "DYAutoPiP.advancesOnEnd(pictureInPictureWindowOpen: pictureInPicture.windowOpen)"
end_block = src.split("AVPlayerItem.didPlayToEndTimeNotification", 1)[1].split("单条循环", 1)[0]
check(gate in end_block, "AVPlayer 播完先看小窗")
bg = src.split("seamAudio.onBackgroundEnded = {", 1)[1].split("\n        }\n", 1)[0]
check(gate in bg, "后台音频播完先看小窗")
print(f"checks failed={fail}")
sys.exit(1 if fail else 0)
