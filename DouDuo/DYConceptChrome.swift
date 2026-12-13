import SwiftUI

/// 概念模式：交互沿用经典（系统 Tab、左右滑切频道、经典评论/分享面板），只换首页外壳——
/// 右缘两根胶囊：上面是互动按钮（透明玻璃，图标同简洁模式，作者头像套在顶端圆弧里），下面是导航（浅黑玻璃，图标：推荐 / 直播 / 信息 / 我的 / 更多；关注收在更多里）。
/// 手指按住导航胶囊：胶囊放大，指下那一格弹出放大镜 + 文字，滑动跟手，松手落在哪格就去哪格。
enum DYConceptMetrics {
    /// 两根胶囊同宽，与简洁模式的按钮胶囊一致
    static let width: CGFloat = DYRailCapsule.width
    /// 离屏幕右缘、底缘：底边要高过屏幕右下角圆弧，否则胶囊下端被圆角切掉
    static let edge: CGFloat = 6
    static let bottom: CGFloat = 34
    /// 作者头像与按钮胶囊顶端圆弧同心：头像直径 = 胶囊宽 - 2 × 这个边距
    static let avatarInset: CGFloat = 4
    static var avatarDiameter: CGFloat { width - avatarInset * 2 }
    static let navItemHeight: CGFloat = 36
    static let navPadding: CGFloat = 4
    static let railSpacing: CGFloat = 2
    /// 「更多」面板每格宽度
    static let moreTile: CGFloat = 70
    /// 对话框尖角伸出的长度，以及尖角中心离面板底边的距离
    static let bubbleTail: CGFloat = 12
    static let bubbleTailBottom: CGFloat = 34
    /// 按钮胶囊图标：简洁模式的 80%
    static let railGlyphScale: CGFloat = 0.8
    /// 两根胶囊之间的缝
    static let gap: CGFloat = 8
    static var navHeight: CGFloat { navItemHeight * 5 + navPadding * 2 }
    /// 按钮胶囊底边离屏幕底缘：坐在导航胶囊正上方
    static var railBottom: CGFloat { bottom + navHeight + gap }
    /// 简介文字、进度条给右侧这一列让出的宽度
    static var trailingReserve: CGFloat { width + edge + 8 }
}

extension EnvironmentValues {
    /// 只有首页推荐/关注流注入 true；搜索、作者页等点开的视频仍是经典样式
    @Entry var dyConceptChrome = false
}

/// 「更多」面板的一格：isOn 为 nil 是普通动作，非 nil 是开关（开着时用主题色高亮）
struct DYConceptMoreItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    var isOn: Bool? = nil
    /// 点完收起面板（跳页类动作收；开关类留着方便连着调）
    var closes = true
    let action: () -> Void
}

@available(iOS 27.1, *)
struct DYConceptNavCapsule: View {
    /// 当前频道；不在首页时为 nil（推荐、直播都不高亮）
    let channel: DYTab?
    let mineSelected: Bool
    let messagesSelected: Bool
    let unread: Int
    let immersive: Bool
    let onChannel: (DYTab) -> Void
    let onMessages: () -> Void
    let onMine: () -> Void
    let onImmersive: () -> Void
    /// 「更多」面板里的格子（由首页提供：关注、搜索、沉浸、各开关、设置）
    let moreItems: [DYConceptMoreItem]
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    /// 「更多」展开：导航胶囊就地变形成玻璃面板
    @State private var moreOpen = false
    /// 手指按住时：(按下的格, 当前指下的格)；松手/被系统取消自动归零
    @GestureState private var touch: Touch?

    private struct Touch: Equatable { var start: Int; var current: Int }
    private struct Entry { let id: String; let title: String; let icon: String; let selected: Bool; let action: () -> Void }

    private var entries: [Entry] {
        [
            Entry(id: "recommend", title: "推荐", icon: channel == .recommend ? "house.fill" : "house",
                  selected: channel == .recommend, action: { onChannel(.recommend) }),
            Entry(id: "live", title: "直播", icon: "dot.radiowaves.left.and.right",
                  selected: channel == .live, action: { onChannel(.live) }),
            Entry(id: "messages", title: unread > 0 ? "信息 · \(unreadText) 条" : "信息",
                  icon: messagesSelected ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right",
                  selected: messagesSelected, action: onMessages),
            Entry(id: "mine", title: "我的", icon: mineSelected ? "person.crop.circle.fill" : "person.crop.circle",
                  selected: mineSelected, action: onMine),
            Entry(id: "more", title: "更多", icon: "ellipsis", selected: moreOpen, action: { setMore(true) }),
        ]
    }

    private var unreadText: String { unread > 99 ? "99+" : String(unread) }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if moreOpen {
                // 点面板外任意处收起；轻压暗让面板浮起来
                Color.black.opacity(0.18)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { setMore(false) }
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            Group {
                if immersive {
                    DYImmersiveExitButton(tint: theme.media.onMedia.color(for: scheme), action: onImmersive)
                } else {
                    // 面板在胶囊左边，像漫画对话框一样从「更多」那格引出来；胶囊本身不被挡
                    HStack(alignment: .bottom, spacing: 4) {
                        if moreOpen {
                            morePanel
                                .padding(.bottom, DYConceptMetrics.navPadding + DYConceptMetrics.navItemHeight / 2
                                         - DYConceptMetrics.bubbleTailBottom)
                                .transition(.scale(scale: 0.2, anchor: .bottomTrailing).combined(with: .opacity))
                        }
                        capsule
                    }
                }
            }
            .padding(.trailing, DYConceptMetrics.edge)
            .padding(.bottom, DYConceptMetrics.bottom)
        }
        .onChange(of: immersive) { _, on in if on { moreOpen = false } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("douyin.conceptDock")
    }

    private func setMore(_ open: Bool) {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { moreOpen = open }
    }

    /// 「更多」玻璃对话框：三列图标格，右缘尖角指向「更多」那格
    private var morePanel: some View {
        let columns = Array(repeating: GridItem(.fixed(DYConceptMetrics.moreTile), spacing: 6), count: 3)
        return VStack(alignment: .trailing, spacing: 10) {
            HStack {
                Text("更多").font(.headline).foregroundStyle(theme.media.onMedia.color(for: scheme))
                Spacer()
                Button { setMore(false) } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(theme.media.onMediaSecondary.color(for: scheme))
                        .frame(width: 30, height: 30).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起")
                .accessibilityIdentifier("douyin.concept.more.close")
            }
            .padding(.leading, 6)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(moreItems) { item in moreTile(item) }
            }
        }
        .padding(14)
        .padding(.trailing, DYConceptMetrics.bubbleTail)
        .frame(width: DYConceptMetrics.moreTile * 3 + 6 * 2 + 28 + DYConceptMetrics.bubbleTail)
        .glassEffect(.regular.tint(Color.black.opacity(0.6)),
                     in: DYSpeechBubble(radius: 26, tail: DYConceptMetrics.bubbleTail, tailBottom: DYConceptMetrics.bubbleTailBottom))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("douyin.concept.morePanel")
    }

    private func moreTile(_ item: DYConceptMoreItem) -> some View {
        let on = item.isOn == true
        let accent = theme.accent.color(for: scheme)
        return Button {
            if item.closes { setMore(false) }
            item.action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: item.icon)
                    .font(.system(size: 20, weight: .medium, design: .rounded))
                    .foregroundStyle(on ? accent : theme.media.onMedia.color(for: scheme))
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(on ? accent.opacity(0.22) : Color.white.opacity(0.1)))
                Text(item.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(theme.media.onMedia.color(for: scheme).opacity(on ? 1 : 0.85))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(width: DYConceptMetrics.moreTile, height: 74)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: item.isOn)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.isOn.map { $0 ? "开" : "关" } ?? "")
        .accessibilityIdentifier(item.id)
    }

    private var capsule: some View {
        let list = entries
        return VStack(spacing: 0) {
            ForEach(list.indices, id: \.self) { i in cell(list[i], index: i) }
        }
        .padding(.vertical, DYConceptMetrics.navPadding)
        .frame(width: DYConceptMetrics.width)
        // 浅黑玻璃：和上面透明的按钮胶囊区分开
        .glassEffect(.regular.tint(Color.black.opacity(0.6)), in: .capsule)
        .environment(\.colorScheme, .dark)
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .updating($touch) { v, state, _ in
                    state = Touch(start: index(v.startLocation.y), current: index(v.location.y))
                }
                .onEnded { v in
                    // 原地点按交给格子自己的按钮；滑到别的格再松手才由这里触发
                    let from = index(v.startLocation.y), to = index(v.location.y)
                    guard from != to, abs(v.location.x - DYConceptMetrics.width / 2) < 70 else { return }
                    list[to].action()
                }
        )
        .overlay(alignment: .topTrailing) { lens(list) }
        .scaleEffect(touch == nil ? 1 : 1.1, anchor: .bottomTrailing)
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: touch)
        .sensoryFeedback(.selection, trigger: touch?.current)
    }

    private func index(_ y: CGFloat) -> Int {
        min(4, max(0, Int((y - DYConceptMetrics.navPadding) / DYConceptMetrics.navItemHeight)))
    }

    @ViewBuilder
    private func cell(_ e: Entry, index i: Int) -> some View {
        let glyph = Image(systemName: e.icon)
            .font(.system(size: 19, weight: e.selected ? .semibold : .regular, design: .rounded))
            .foregroundStyle(Color.white.opacity(e.selected ? 1 : 0.62))
            .overlay(alignment: .topTrailing) {
                if e.id == "messages" && unread > 0 {
                    Text(unreadText)
                        .font(.system(size: 10, weight: .bold)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(Capsule().fill(theme.status.danger.color(for: scheme)))
                        .fixedSize()
                        .offset(x: 9, y: -6)
                        .accessibilityHidden(true)
                }
            }
            .opacity(touch?.current == i ? 0 : 1)
            .frame(width: DYConceptMetrics.width, height: DYConceptMetrics.navItemHeight)
            .contentShape(Rectangle())
        Button(action: e.action) { glyph }
            .buttonStyle(.plain)
            .accessibilityLabel(e.title)
            .accessibilityIdentifier(e.id == "messages" ? "douyin.tab.messages" : e.id == "more" ? "douyin.more" : "douyin.concept.\(e.id)")
            .accessibilityValue(e.id == "messages" && unread > 0 ? "\(unread) 条未读" : e.selected ? "已选择" : "")
    }

    /// 放大镜：指下那一格的图标放大显示在一颗玻璃圆里，左边跟一块文字
    @ViewBuilder
    private func lens(_ list: [Entry]) -> some View {
        if let t = touch {
            let e = list[t.current]
            let d: CGFloat = 54
            HStack(spacing: 6) {
                Text(e.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .fixedSize()
                    .padding(.horizontal, 12).frame(height: 32)
                    .glassEffect(.regular.tint(Color.black.opacity(0.6)), in: .capsule)
                Image(systemName: e.icon)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: d, height: d)
                    .glassEffect(.clear, in: .circle)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
            }
            .environment(\.colorScheme, .dark)
            .offset(x: (d - DYConceptMetrics.width) / 2 - 2,
                    y: DYConceptMetrics.navPadding + DYConceptMetrics.navItemHeight * (CGFloat(t.current) + 0.5) - d / 2)
            .allowsHitTesting(false)
            .transition(.scale(scale: 0.6, anchor: .trailing).combined(with: .opacity))
            .accessibilityHidden(true)
        }
    }
}

/// 漫画对话框：圆角矩形 + 右缘一个弯弯的尖角（尖角指向右边的「更多」）
struct DYSpeechBubble: Shape {
    var radius: CGFloat
    var tail: CGFloat
    /// 尖角中心离底边的距离
    var tailBottom: CGFloat

    func path(in rect: CGRect) -> Path {
        let body = CGRect(x: rect.minX, y: rect.minY, width: rect.width - tail, height: rect.height)
        let r = min(radius, body.height / 2, body.width / 2)
        let cy = min(max(rect.maxY - tailBottom, body.minY + r + 10), body.maxY - r - 10)
        let half: CGFloat = 10
        var p = Path()
        p.move(to: CGPoint(x: body.minX + r, y: body.minY))
        p.addLine(to: CGPoint(x: body.maxX - r, y: body.minY))
        p.addArc(center: CGPoint(x: body.maxX - r, y: body.minY + r), radius: r,
                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: body.maxX, y: cy - half))
        // 尖角：上沿微凹、下沿微凸，像手画的对话框
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: cy + 3), control: CGPoint(x: body.maxX + tail * 0.45, y: cy - 2))
        p.addQuadCurve(to: CGPoint(x: body.maxX, y: cy + half), control: CGPoint(x: body.maxX + tail * 0.35, y: cy + half - 1))
        p.addLine(to: CGPoint(x: body.maxX, y: body.maxY - r))
        p.addArc(center: CGPoint(x: body.maxX - r, y: body.maxY - r), radius: r,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: body.minX + r, y: body.maxY))
        p.addArc(center: CGPoint(x: body.minX + r, y: body.maxY - r), radius: r,
                 startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: body.minX, y: body.minY + r))
        p.addArc(center: CGPoint(x: body.minX + r, y: body.minY + r), radius: r,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}
