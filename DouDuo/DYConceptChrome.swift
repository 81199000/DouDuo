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

@available(iOS 27.1, *)
struct DYConceptNavCapsule<More: View>: View {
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
    @ViewBuilder let more: () -> More
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    /// 手指按住时：(按下的格, 当前指下的格)；松手/被系统取消自动归零
    @GestureState private var touch: Touch?

    private struct Touch: Equatable { var start: Int; var current: Int }
    private struct Entry { let id: String; let title: String; let icon: String; let selected: Bool; let action: (() -> Void)? }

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
            // 更多是系统菜单，只能点开；滑过去松手不触发
            Entry(id: "more", title: "更多", icon: "ellipsis", selected: false, action: nil),
        ]
    }

    private var unreadText: String { unread > 99 ? "99+" : String(unread) }

    var body: some View {
        Group {
            if immersive {
                DYImmersiveExitButton(tint: theme.media.onMedia.color(for: scheme), action: onImmersive)
            } else {
                capsule
            }
        }
        .padding(.trailing, DYConceptMetrics.edge)
        .padding(.bottom, DYConceptMetrics.bottom)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("douyin.conceptDock")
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
                    list[to].action?()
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
        if let action = e.action {
            Button(action: action) { glyph }
                .buttonStyle(.plain)
                .accessibilityLabel(e.title)
                .accessibilityIdentifier(e.id == "messages" ? "douyin.tab.messages" : "douyin.concept.\(e.id)")
                .accessibilityValue(e.id == "messages" && unread > 0 ? "\(unread) 条未读" : e.selected ? "已选择" : "")
        } else {
            Menu { more() } label: { glyph }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .accessibilityLabel("更多")
                .accessibilityIdentifier("douyin.more")
        }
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
