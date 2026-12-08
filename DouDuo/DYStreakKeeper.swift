import Foundation
import SwiftUI
import UIKit

/// 一个「每天要续火花」的会话。只存会话 id（imapi 里的原值，不带 `conversation:` 前缀）和当时的名字，
/// 名字只用于设置页显示，改了名也不影响发送——发送永远按 id 找会话。
struct DYStreakTarget: Codable, Identifiable, Equatable {
    let id: String
    var name: String
}

/// 每日自动续火花。
///
/// 规则只有一条：只对「设置页里勾选过」的单聊，每天自动发一条，且只发一次。
/// 默认零点刚过（00:00:03）发；那个时刻 App 没开着，就在下次启动/回前台时补发。
///
/// 幂等判据是聊天记录里「今天我方是否已发过非系统消息」，不是本地自己记的账。
/// 所以手动聊过、网页聊过、换设备都不会重复发；本地的 `lastRunDay` 只是少拉几次会话列表。
///
/// 发送走 `DYNativeIM.sendText`，和用户在聊天页手打一条走的是同一个接口、同一套票据与身份令牌流程，
/// 没有引入任何第三方 SDK 或动态库。
///
/// 风险说明：自动发消息属于平台不鼓励的行为。因此每天每会话最多一条、目标之间随机间隔、
/// 失败不重试、只在 App 前台运行。
@MainActor
final class DYStreakKeeper: ObservableObject {
    static let shared = DYStreakKeeper()

    private enum Keys {
        static let enabled = "douduo_streak_auto_v1"
        static let hour = "douduo_streak_hour_v1"
        static let text = "douduo_streak_text_v1"
        static let targets = "douduo_streak_targets_v1"
    }

    /// 零点刚过。原来默认 9 点是怕半夜发像机器人，但火花按自然日清零，
    /// 零点后发才是当天第一次发言；错过这个点就由启动补发兜底。
    static let defaultHour = 0
    static let defaultText = "打个卡"
    /// 每个目标之间的随机间隔
    private static let sendGap: ClosedRange<Int> = 35...80

    @Published private(set) var enabled: Bool
    @Published var hour: Int {
        didSet { defaults.set(hour, forKey: Keys.hour); scheduleNextRun() }
    }
    @Published var text: String { didSet { defaults.set(text, forKey: Keys.text) } }
    @Published private(set) var targets: [DYStreakTarget]
    @Published private(set) var running = false
    /// 最近一次执行的结果，给设置页看（不落盘）
    @Published private(set) var lastResult: String?

    private let defaults = UserDefaults.standard
    /// 已经跑过的自然日（yyyy 累计天数），只在内存里；跨天自动允许再跑一次。
    private var lastRunDay = -1
    /// 零点定时器。App 进后台就取消，回前台按「下一次设定时刻」重排。
    private var scheduled: Task<Void, Never>?

    private init() {
        enabled = defaults.object(forKey: Keys.enabled) as? Bool ?? false
        let storedHour = defaults.object(forKey: Keys.hour) as? Int ?? Self.defaultHour
        hour = min(max(storedHour, 0), 23)
        text = defaults.string(forKey: Keys.text) ?? Self.defaultText
        if let data = defaults.data(forKey: Keys.targets),
           let list = try? JSONDecoder().decode([DYStreakTarget].self, from: data) {
            targets = list
        } else {
            targets = []
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: Keys.enabled)
        if value { scheduleNextRun() } else { cancelNextRun() }
    }

    // MARK: - 勾选的会话

    func isTarget(_ conversationID: String) -> Bool {
        targets.contains { $0.id == conversationID }
    }

    func toggleTarget(_ conversationID: String, name: String) {
        if let i = targets.firstIndex(where: { $0.id == conversationID }) {
            targets.remove(at: i)
        } else {
            targets.append(DYStreakTarget(id: conversationID, name: name))
        }
        persistTargets()
    }

    func removeTarget(_ conversationID: String) {
        targets.removeAll { $0.id == conversationID }
        persistTargets()
    }

    private func persistTargets() {
        defaults.set(try? JSONEncoder().encode(targets), forKey: Keys.targets)
    }

    // MARK: - 定时与补发

    /// 排下一次设定时刻（默认 00:00:03）。App 串后台时 Timer/Task 会被冻结，
    /// 所以进后台取消、回前台重排；真错过了就靠 `tick()` 在启动时补发。
    func scheduleNextRun() {
        guard enabled else { return }
        scheduled?.cancel()
        scheduled = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                let now = Date()
                let when = DateComponents(hour: self.hour, minute: 0, second: 3)
                guard let next = Calendar.current.nextDate(after: now, matching: when,
                                                           matchingPolicy: .nextTime) else { return }
                try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSince(now))))
                guard !Task.isCancelled else { return }
                await self.tick()
            }
        }
    }

    func cancelNextRun() {
        scheduled?.cancel()
        scheduled = nil
    }

    private func currentDay() -> Int {
        Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? -1
    }

    /// App 启动 / 回前台时调用。零点没开着的情况在这里补发；
    /// 今天已经跑过、还没到设定时刻、App 不在前台，都不动。
    func tick() async {
        guard enabled, !running, !targets.isEmpty else { return }
        let day = currentDay()
        guard day != lastRunDay else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        guard Calendar.current.component(.hour, from: Date()) >= hour else { return }
        guard DYNative.enabled else { lastResult = "需要打开原生私信"; return }
        lastRunDay = day
        await run(reason: "auto")
    }

    /// 设置页「立即续一次」。跳过时刻判断，但仍遵守「今天聊过就跳过」。
    func runNow() async {
        guard !running else { return }
        guard !targets.isEmpty else { lastResult = "还没有勾选会话"; return }
        guard DYNative.enabled else { lastResult = "需要打开原生私信"; return }
        await run(reason: "manual")
    }

    private func run(reason: String) async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { lastResult = "先填要发的内容"; return }

        running = true
        defer { running = false }

        let list: [DYIMConversation]
        do {
            list = try await DYNativeIM.shared.loadConversations(maxPages: 6)
        } catch {
            let why = error.localizedDescription
            lastResult = "读取会话失败：\(why)"
            DYLiveModel.log("DDSTREAK \(reason) list-fail \(why)")
            // 拉取失败不算「今天跑过」，回前台还能再试。
            if reason == "auto" { lastRunDay = -1 }
            return
        }
        let byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let me = DYNativeIM.shared.selfUID
        guard me > 0 else {
            lastResult = "还没拿到自己的账号信息，稍后再试"
            DYLiveModel.log("DDSTREAK \(reason) abort self-uid=0")
            if reason == "auto" { lastRunDay = -1 }
            return
        }
        let todayStart = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 * 1000

        var sent = 0, skipped = 0, failed = 0
        for target in targets {
            if Task.isCancelled { break }
            guard let c = byID[target.id], c.type == 1 else {
                // 群聊不续火花（火花的语义是两个人之间），找不到的会话直接跳过
                skipped += 1
                continue
            }
            do {
                let recent = try await DYNativeIM.shared.recentMessages(c, limit: 10)
                // 今天我方已经发过 → 这条会话今天不用再动
                if recent.contains(where: { $0.sender == me && Double($0.createdMS) >= todayStart && !$0.isSystem }) {
                    skipped += 1
                    continue
                }
                _ = try await DYNativeIM.shared.sendText(body, to: c.id)
                sent += 1
                DYLiveModel.log("DDSTREAK \(reason) sent conv=\(c.id.suffix(6))")
                // 中间隔一段时间再发下一个：连着发十几条是明显的机器行为
                try? await Task.sleep(for: .seconds(Int.random(in: Self.sendGap)))
            } catch {
                failed += 1
                DYLiveModel.log("DDSTREAK \(reason) fail conv=\(target.id.suffix(6)) \(error)")
                // 失败不重试：可能是风控提示，硬试只会更糟
            }
        }
        lastResult = "今天新续 \(sent) 个，已聊过 \(skipped) 个" + (failed > 0 ? "，失败 \(failed) 个" : "")
        DYLiveModel.log("DDSTREAK \(reason) done sent=\(sent) skip=\(skipped) fail=\(failed) targets=\(targets.count)")
    }
}
