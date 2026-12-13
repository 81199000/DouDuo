import SwiftUI

/// 概念模式：交互沿用经典（系统 Tab、左右滑切频道、经典评论/分享面板），只换首页外壳——
/// 互动按钮像官方抖音一样无底板、贴屏幕右缘；导航收进右下角贴底的竖向玻璃胶囊（关注 / 推荐 / 直播 / 我的 / 更多）。
enum DYConceptMetrics {
    /// 胶囊离屏幕右缘、底缘的距离（再小会被 iPhone 圆角切掉）
    static let edge: CGFloat = 6
    static let bottom: CGFloat = 14
    static let width: CGFloat = 52
    static let itemHeight: CGFloat = 42
    static let verticalPadding: CGFloat = 6
    static var capsuleHeight: CGFloat { itemHeight * 5 + verticalPadding * 2 }
    /// 视频页右侧按钮列的底边离屏幕底缘的距离：坐在胶囊正上方
    static var railBottom: CGFloat { bottom + capsuleHeight + 14 }
    /// 简介文字、进度条给右侧这一列让出的宽度
    static var trailingReserve: CGFloat { width + edge + 8 }
}

extension EnvironmentValues {
    /// 只有首页推荐/关注流注入 true；搜索、作者页等点开的视频仍是经典样式
    @Entry var dyConceptChrome = false
}

@available(iOS 27.1, *)
struct DYConceptNavCapsule<More: View>: View {
    /// 当前频道；不在首页时为 nil（三个频道都不高亮）
    let channel: DYTab?
    let mineSelected: Bool
    let unread: Int
    let immersive: Bool
    let onChannel: (DYTab) -> Void
    let onMine: () -> Void
    let onImmersive: () -> Void
    @ViewBuilder let more: () -> More
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if immersive {
                DYImmersiveExitButton(tint: theme.media.onMedia.color(for: scheme), action: onImmersive)
            } else {
                VStack(spacing: 0) {
                    ForEach([DYTab.follow, .recommend, .live], id: \.self) { c in
                        Button { onChannel(c) } label: { label(c.title, selected: channel == c) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("douyin.concept.\(c)")
                            .accessibilityValue(channel == c ? "已选择" : "")
                    }
                    Button(action: onMine) { label("我的", selected: mineSelected) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("douyin.concept.mine")
                        .accessibilityValue(mineSelected ? "已选择" : "")
                    Menu { more() } label: { label("更多", selected: false, dot: unread > 0) }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("douyin.more")
                        .accessibilityValue(unread > 0 ? "\(unread) 条未读" : "")
                }
                .padding(.vertical, DYConceptMetrics.verticalPadding)
                .frame(width: DYConceptMetrics.width)
                .ddMediaGlassCapsule()
            }
        }
        .padding(.trailing, DYConceptMetrics.edge)
        .padding(.bottom, DYConceptMetrics.bottom)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("douyin.conceptDock")
    }

    private func label(_ title: String, selected: Bool, dot: Bool = false) -> some View {
        Text(title)
            .font(.subheadline.weight(selected ? .bold : .medium))
            .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.62))
            .overlay(alignment: .topTrailing) {
                if dot {
                    Circle().fill(theme.status.danger.color(for: scheme))
                        .frame(width: 7, height: 7)
                        .offset(x: 6, y: -3)
                }
            }
            .frame(width: DYConceptMetrics.width, height: DYConceptMetrics.itemHeight)
            .contentShape(Rectangle())
    }
}
