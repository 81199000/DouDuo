#!/usr/bin/env python3
"""原生发私信（转发卡片 / 发文字）必须关：imapi 发送会被风控 KICK 并作废登录。"""
from pathlib import Path
root = Path(__file__).resolve().parent.parent / "DouDuo"
sw = (root / "DYNativeSwitchScreen.swift").read_text()
im = (root / "DYNativeIM.swift").read_text()
checks = [
    ("转发、发文字开关固定关", "case .forward, .imText: false" in sw),
    ("其余开关仍开", "default: true" in sw),
    ("发送总闸关", "static let directSendAllowed = false" in im),
    ("sendContent 先过总闸", "guard Self.directSendAllowed else {" in im),
]
bad = [n for n, ok in checks if not ok]
assert not bad, "失败: " + ", ".join(bad)
print("✅ 原生发私信已关（转发走分享框、发文字走网页输入框）")
