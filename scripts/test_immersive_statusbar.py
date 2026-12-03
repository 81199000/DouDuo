"""沉浸模式隐藏状态栏（时间 / 信号）：根视图按 DDStatusBarPolicy.hidden 藏，两种首页宿主都要上报沉浸状态。"""
import pathlib, re
root = pathlib.Path(__file__).resolve().parent.parent / "DouDuo"
app = (root / "DouDuoApp.swift").read_text()
feed = (root / "DouyinFeedView.swift").read_text()
assert ".statusBarHidden(statusBar.hidden)" in app, "根视图要按合并后的 hidden 藏状态栏"
m = re.search(r"final class DDStatusBarPolicy: ObservableObject \{(.*?)\n\}", app, re.S)
assert m, "缺 DDStatusBarPolicy"
assert "@Published var immersive = false" in m.group(1)
assert re.search(r"var hidden: Bool \{ liveRoom \|\| immersive \}", m.group(1)), "直播间和沉浸任一开着都要藏"
assert ".onChange(of: immersiveOn, initial: true) { _, on in DDStatusBarPolicy.shared.immersive = on }" in feed, "上游首页要上报沉浸"
assert ".onChange(of: statusBarImmersive, initial: true) { _, on in DDStatusBarPolicy.shared.immersive = on }" in feed, "经典首页要上报沉浸"
assert feed.count("DDStatusBarPolicy.shared.immersive = false") == 2, "两种宿主消失时都要复位"
m = re.search(r"private var statusBarImmersive: Bool \{(.*?)\n    \}", feed, re.S)
assert m and "cleanScreen" in m.group(1) and "DYImmersiveState.shared.on" in m.group(1) and "mainTab == .home" in m.group(1), \
    "经典首页：底栏沉浸按钮和更多菜单沉浸都算，只在首页"
print("ok immersive status bar")
