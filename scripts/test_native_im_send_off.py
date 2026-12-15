#!/usr/bin/env python3
"""原生发私信必须关：imapi 发送会被风控 KICK 并作废登录。
转发：好友列表原生，发送交给后台网页分享框；发文字走网页输入框。"""
from pathlib import Path
root = Path(__file__).resolve().parent.parent / "DouDuo"
sw = (root / "DYNativeSwitchScreen.swift").read_text()
im = (root / "DYNativeIM.swift").read_text()
msg = (root / "DouyinMessages.swift").read_text()
checks = [
    ("发文字开关固定关", "case .imText: false" in sw),
    ("转发原生列表仍开", "case .forward, .imText" not in sw and "default: true" in sw),
    ("发送总闸关", "static let directSendAllowed = false" in im),
    ("sendContent 先过总闸", "guard Self.directSendAllowed else {" in im),
    ("转发直发要过总闸", "if Self.nativeCard, DYNativeIM.directSendAllowed, !layoutFixture, let item, let conv = nativeConversationIDs[contact.id] {" in msg),
    ("网页兜底走官方 confirmSharee", "await window.__ddNativeForward.send(expected, recipient, note)" in msg),
    ("网页列表里找不到人时提示", "网页分享列表里没有这位朋友" in msg),
]
bad = [n for n, ok in checks if not ok]
assert not bad, "失败: " + ", ".join(bad)
print("✅ 原生发私信已关（转发原生选人、网页分享框发送；发文字走网页输入框）")
