#!/usr/bin/env python3
"""黑边填充：五种方式，省电的几种不取帧 / 低帧率单层。"""
import pathlib, sys
R = pathlib.Path(__file__).resolve().parent.parent / "DouDuo"
f = (R / "DYLetterboxFill.swift").read_text()
v = (R / "DYVideoAmbient.swift").read_text()
sv = (R / "ShortVideoPlayer.swift").read_text()
lp = (R / "DYFeedLivePage.swift").read_text()
lr = (R / "DouyinLiveRoom.swift").read_text()
la = (R / "DYLiveAmbient.swift").read_text()
fails = []
def check(ok, msg):
    print(("PASS " if ok else "FAIL ") + msg)
    if not ok: fails.append(msg)

for c in ("black = 0", "coverTint = 1", "coverBlur = 2", "lowPower = 3", "realtime = 4"):
    check(c in f, f"填充方式：{c}")
check("old > 0 ? realtime : black" in f, "没设过新选项时沿用旧环境光开关")
check("ImageCache.shared.loadThumb(url, maxPixel: 96)" in f and "NSCache<NSURL, DYCoverArt>" in f, "封面只取小图、处理一次并缓存")
check("CADisplayLink" not in f and "Timer(" not in f, "封面填充不跑定时器 / 不取帧")
check("CAFrameRateRange(minimum: 1, maximum: 3, preferred: 2)" in v, "省电环境光每秒 2 帧")
lm = v[v.index("    private func layoutMirrors() {"):]
check("imageView.layer.mask = nil" in lm[:600], "省电环境光不挂遮罩（单层）")
check("let k = 16 / max(src.extent.width, 1)" in v, "省电环境光 16px 小图")
check("letterbox.followsVideo, vlc == nil, let player" in sv, "短视频只有跟随画面的两种才取帧")
check("DYCoverBackdrop(url: posterURL" in sv, "短视频封面填充用 posterURL")
check("ambientLevel > 0, letterbox.followsVideo" in lp and "DYCoverBackdrop(url: live.cover" in lp, "推荐直播：封面类不截画面")
check("letterbox != .black ? .clear : .black" in lr, "直播间：非纯黑时画面留边透明")
check("DYLetterboxFill.current == .lowPower ? 1.0 : interval" in la, "直播省电环境光每秒 1 张")
fv = (R / "DouyinFeedView.swift").read_text()
check("_ = await DYCoverArt.load(c)" in fv, "预热池提前算好封面色")
check("if let style = letterbox.coverStyle {" in sv and "if let style = letterbox.coverStyle, isActive" not in sv, "封面填充不等当前条才画")
check("if let hit = DYCoverArt.cached(url)" in f and ".animation(.easeOut(duration: 0.25), value: art == nil)" not in f, "已缓存的同步显示、不淡入")
sys.exit(1 if fails else 0)
