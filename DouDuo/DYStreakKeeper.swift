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
/// 抖音的「火花」是连续聊天天数：当天双方都发过消息才续上，断一天就清零。
/// 这里做的事很小：每天在设定时刻之后，对用户勾选的会话检查「今天我自己发过没有」，
/// 没有才用原生 IM 发一条，发过就跳过。判断依据是聊天记录里我方今天的消息，
/// 不是本地自己记的账——换设备、手动聊过、网页聊过都不会重复发。
///
/// 发送走 `DYNativeIM.sendText`，和用户在聊天页手打一条走的是同一个接口、同一套票据与身份令牌流程，
/// 没有引入任何第三方 SDK 或动态库（iOS 沙盒里也不存在「插件」这种东西，能注入的只有隐藏网页的 JS，
/// 那条路 DOM 一改版就废，反而更脆）。
///
/// 风险说明：自动化发消息属于抖音用户协议不鼓励的行为，频率过高会触发风控（验证码、限制私信甚至影响登录）。
/// 所以这里限制成：每天每会话最多一条、目标之间随机间隔、失败不重试、只在 App 前台运行。
@MainActor
final class DYStreakKeeper: ObservableObject {
    static let shared = DYStreakKeeper()

    private enum Keys {
        static let enabled = "douduo_streak_auto_v1"
        static let hour = "douduo_streak_hour_v1"
        static let text = "douduo_streak_text_v1"
        static let targets = "douduo_streak_targets_v1"
        static let autoInclude = "douduo_streak_auto_include_v1"
    }

    /// 默认 9 点之后才动手：半夜发消息既不像人，也更容易被判定异常
    static let defaultHour = 9
    static let defaultText = "打个卡"
    /// 两次自动检查的最小间隔。判断逻辑本身是幂等的，这个间隔只是为了不反复拉会话列表。
    private static let minInterval: TimeInterval = 30 * 60
    /// 每个目标之间的随机间隔，避免机器味
    private static let sendGap: ClosedRange<Int> = 35...80

    @Published private(set) var enabled: Bool
    @Published var hour: Int { didSet { defaults.set(hour, forKey: Keys.hour) } }
    @Published var text: String { didSet { defaults.set(text, forKey: Keys.text) } }
    @Published private(set) var targets: [DYStreakTarget]
    /// 自动把「缓存里带火花标记的单聊」也纳入目标，不用一个个勾。默认关：
    /// 火花标记来自网页版 DOM，可能已经过期，误发一条无意义消息的代价虽然小，但没必要默认替用户做决定。
    @Published var autoIncludeStreaked: Bool { didSet { defaults.set(autoIncludeStreaked, forKey: Keys.autoInclude) } }
    @Published private(set) var running = false
    /// 最近一次自动检查的结果，给设置页看（不落盘）
    @Published private(set) var lastResult: String?

    private let defaults = UserDefaults.standard
    private var lastAttempt = Date.distantPast

    private init() {
        enabled = defaults.object(forKey: Keys.enabled) as? Bool ?? false
        let storedHour = defaults.object(forKey: Keys.hour) as? Int ?? Self.defaultHour
        hour = min(max(storedHour, 0), 23)
        text = defaults.string(forKey: Keys.text) ?? Self.defaultText
        autoIncludeStreaked = defaults.bool(forKey: Keys.autoInclude)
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
    }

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

    /// 本次真正要处理的会话：手动勾选的 + （开关打开时）缓存里带火花标记的单聊。
    /// 缓存那份来自网页版私信列表（`DYConversationRow.streak`），所以「自动检索和谁有火花」
    /// 不额外发请求，代价是必须先打开过一次「信息」页，缓存里才有标记。
    private func effectiveTargets() -> [(id: String, name: String)] {
        var list: [(id: String, name: String)] = targets.map { (id: $0.id, name: $0.name) }
        guard autoIncludeStreaked else { return list }
        var known = Set(list.map(\.id))
        for row in DYMessageCache.shared.snapshot.conversations where row.kind == 1 && row.streak != nil {
            let id = row.id.hasPrefix("conversation:") ? String(row.id.dropFirst("conversation:".count)) : row.id
            if known.insert(id).inserted { list.append((id: id, name: row.name)) }
        }
        return list
    }

    /// App 回前台时调用。幂等：今天已经聊过的会话不会重复发。
    func tick() async {
        guard enabled, !running else { return }
        guard !effectiveTargets().isEmpty else { return }
        guard Date().timeIntervalSince(lastAttempt) >= Self.minInterval else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        guard Calendar.current.component(.hour, from: Date()) >= hour else { return }
        guard DYNative.enabled else { lastResult = "需要打开原生私信"; return }
        lastAttempt = Date()
        await run(reason: "auto")
    }

    /// 设置页「立即续一次」。跳过时刻判断，但仍遵守「今天发过就跳过」。
    func runNow() async {
        guard !running else { return }
        guard !effectiveTargets().isEmpty else { lastResult = "还没有可选会话"; return }
        guard DYNative.enabled else { lastResult = "需要打开原生私信"; return }
        await run(reason: "manual")
    }

    private func run(reason: String) async {
        // 空消息发不出去也没意义，先挡掉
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
            return
        }
        let byID = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let me = DYNativeIM.shared.selfUID
        guard me > 0 else {
            lastResult = "还没拿到自己的账号信息，稍后再试"
            DYLiveModel.log("DDSTREAK \(reason) abort self-uid=0")
            return
        }
        let todayStart = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 * 1000

        var sent = 0, skipped = 0, failed = 0
        let queue = effectiveTargets()
        for target in queue {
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
        DYLiveModel.log("DDSTREAK \(reason) done sent=\(sent) skip=\(skipped) fail=\(failed) targets=\(queue.count)")
    }
}
