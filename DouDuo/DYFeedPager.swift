import SwiftUI

/// 推荐流的竖向分页器：默认 / 简洁 / 极简 / 经典四种界面共用这一份。改分页行为只改这里。
/// 做法同火山点播短视频示例（VEPageViewController）：滚动区高度 = 条数 × 页高，但只真正放「上一条 / 当前 / 下一条」三页，
/// 每页按自己的序号钉在固定位置；滚动本身不改任何状态，SwiftUI 不用每帧重算布局。
/// 换页后新邻居晚一拍再挂、旧页晚一拍再拆，避开起播那一帧。
struct DYFeedPager<Page: View>: View {
    let items: [DYAweme]
    @Binding var currentID: String?
    @Binding var scrollID: String?
    @Binding var userScrolling: Bool
    @Binding var scrollEndTask: Task<Void, Never>?
    var pageAxes: Axis.Set = .vertical
    /// 第二个参数 = 这一条是不是当前条，用分页器自己读到的 currentID 算。
    @ViewBuilder let page: (DYAweme, Bool) -> Page

    /// 挂真页面的条目（当前 ±1）。换页时先只保证当前条在里面，邻居延后补
    @State private var mounted: [String] = []
    @State private var shiftTask: Task<Void, Never>?
    @State private var jumpToken = 0
    static var shiftDelay: TimeInterval { 0.3 }

    var body: some View {
        GeometryReader { geo in
            let h = max(geo.size.height, 1)
            ScrollView(.vertical) {
                ZStack(alignment: .top) {
                    Color.clear.frame(width: geo.size.width, height: h * CGFloat(max(items.count, 1)))
                    ForEach(slots, id: \.item.id) { slot in
                        Group {
                            if slot.mounted {
                                page(slot.item, slot.item.id == currentID)
                            } else {
                                DYPagerPlaceholder(item: slot.item, showsCover: true)
                            }
                        }
                        .frame(width: geo.size.width, height: h)
                        .clipped()
                        .offset(y: CGFloat(slot.index) * h)
                        .id(slot.item.id)
                    }
                }
                .frame(width: geo.size.width, height: h * CGFloat(max(items.count, 1)), alignment: .top)
                .background(DYPagingSpeedBridge(ids: items.map(\.id), currentID: $currentID, jumpToken: jumpToken))
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.always)
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
        .simultaneousGesture(DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                scrollEndTask?.cancel()
                if !userScrolling { userScrolling = true }
            }
            .onEnded { _ in
                scrollEndTask = Task {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    guard !Task.isCancelled else { return }
                    userScrolling = false
                }
            })
        .onAppear {
            scrollID = currentID
            if let id = currentID { DDAudioFloor.commit(id, via: "appear") }
            mounted = window(around: currentID)
            jumpToken &+= 1
        }
        .onChange(of: currentID) { _, id in
            if let id { DDAudioFloor.commit(id, via: "current") }
            // 当前条立刻挂上（通常本来就是邻居）；新邻居 / 拆旧页放到起播之后
            if let id, !mounted.contains(id) { mounted.append(id) }
            scheduleShift()
            // 手滑停住时已经对齐，这里是空操作；程序直接改当前条（刷新、不感兴趣、无动画连播）时滚过去
            jumpToken &+= 1
        }
        .onChange(of: items.map(\.id)) { _, _ in
            if let id = currentID, !mounted.contains(id) { mounted.append(id) }
            scheduleShift()
            jumpToken &+= 1
        }
        // 外部直接改当前条（刷新、切界面、自动连播没有动画时）：滚过去
        .onChange(of: scrollID) { _, id in
            guard let id, id == currentID else { return }
            jumpToken &+= 1
        }
    }

    private struct Slot { let item: DYAweme; let index: Int; let mounted: Bool }

    /// 当前 ±2 的格子：在 mounted 里的挂真页面（换页后旧邻居多留一拍），其余只放封面
    private var slots: [Slot] {
        guard let id = currentID, let i = items.firstIndex(where: { $0.id == id }) else {
            return items.prefix(2).enumerated().map { Slot(item: $1, index: $0, mounted: mounted.contains($1.id)) }
        }
        let lo = max(0, i - 2), hi = min(items.count - 1, i + 2)
        guard lo <= hi else { return [] }
        return (lo...hi).map { k in
            let it = items[k]
            return Slot(item: it, index: k, mounted: k == i || mounted.contains(it.id))
        }
    }

    private func window(around id: String?) -> [String] {
        guard let id, let i = items.firstIndex(where: { $0.id == id }) else { return items.prefix(2).map(\.id) }
        return items[max(0, i - 1)...min(items.count - 1, i + 1)].map(\.id)
    }

    private func scheduleShift() {
        shiftTask?.cancel()
        shiftTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.shiftDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            let next = window(around: currentID)
            if next != mounted { mounted = next }
        }
    }
}
