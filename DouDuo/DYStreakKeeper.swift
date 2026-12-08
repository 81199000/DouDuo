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
/// 发送走 `DYNativeIM.sendTextReceipt`（imapi 直发）。注意：聊天页默认走的是网页输入框那条路
/// （`DYNative.imSendEnabled` 默认关），两条路的「成功」含义不一样——见 `deliveryState` 的注释。
/// 这里的每条都会再核对一遍「对方是否可见」，看不到就不报成功。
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
        DYLiveModel.log("DDSTREAK auto start targets=\(targets.count) day=\(day)")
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
        DYLiveModel.log("DDSTREAK \(reason) begin targets=\(targets.count) len=\(body.count)")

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

        var submitted = 0, delivered = 0, held = 0, retried = 0, skipped = 0, failed = 0, stranger = 0
        for target in targets {
            if Task.isCancelled { break }
            guard let c = byID[target.id], c.type == 1 else {
                // 群聊不续火花（火花的语义是两个人之间），找不到的会话直接跳过
                skipped += 1
                continue
            }
            // 陌生人「待回复」会话：抖音在对方回复或关注你之前只允许一条文字，
            // 再发只会落进「消息请求」箱，对方主列表根本收不到（就是日志里的 pending）。
            // 只用 mode!=0 **且** onlySystem 作条件：对方已经回过话的 mode!=0 会话照常发，由 deliveryState 判定。
            if c.mode != 0, c.onlySystem {
                stranger += 1
                DYLiveModel.log("DDSTREAK \(reason) skip pending-stranger conv=\(c.id.suffix(6)) mode=\(c.mode)")
                continue
            }
            do {
                var didRetry = false
                let recent = try await DYNativeIM.shared.recentMessages(c, limit: 30)
                // 今天我方发过、**并且对方看得到** → 这条会话今天不用再动。
                // 只认「我发过」不够：服务端收下了但对方不可见的影子消息（status=1、s:visible 只列自己）
                // 会把会话永久判成「今天已聊过」，从此再也不发——这正是「界面显示成功、对方收不到」的死循环。
                let mineToday = recent.filter { $0.sender == me && Double($0.createdMS) >= todayStart && !$0.isSystem }
                if mineToday.contains(where: { $0.status == 0 && (c.peerUID == 0 || $0.visible(to: c.peerUID)) }) {
                    skipped += 1
                    DYLiveModel.log("DDSTREAK \(reason) skip already-chatted conv=\(c.id.suffix(6))")
                    continue
                }
                if !mineToday.isEmpty {
                    // 今天发过、但对方看不到：不算「已聊过」，照常补发一条，并留证据
                    DYLiveModel.log("DDSTREAK \(reason) phantom conv=\(c.id.suffix(6)) n=\(mineToday.count) status=\(mineToday.map { String($0.status) }.joined(separator: ","))")
                }
                // 发送前基线：之后回读时只认「本次新增」的消息，不把旧消息当成本次成功
                let baseline = DYIMMessageBaseline(serverIDs: Set(recent.map(\.serverID)),
                                                   clientIDs: Set(recent.map(\.clientID).filter { !$0.isEmpty }))
                var receipt = try await DYNativeIM.shared.sendTextReceipt(body, to: c.id, baseline: baseline)
                submitted += 1
                DYLiveModel.log("DDSTREAK \(reason) submitted conv=\(c.id.suffix(6)) server=\(receipt.serverID > 0)")
                // 回执只代表服务端收下了。再核对一遍对方是否看得到：看不到就是「假成功」。
                var state = await DYNativeIM.shared.deliveryState(c, clientID: receipt.clientID, text: body,
                                                                 since: receipt.sentAt, baseline: baseline, attempts: 4)
                if state == .missing {
                    // 再等一会儿：消息落库/同步有延迟，先别急着重发
                    try? await Task.sleep(for: .seconds(3))
                    state = await DYNativeIM.shared.deliveryState(c, clientID: receipt.clientID, text: body,
                                                                 since: receipt.sentAt, baseline: baseline, attempts: 2)
                }
                if state == .missing, !didRetry {
                    // 服务端确实查不到这条（等于没发出去）：换一个新的 client_message_id 补发一次。
                    // 只有在 missing 时才补发——held（审核中/仅自己可见）重发只会多出一条。
                    didRetry = true
                    retried += 1
                    DYLiveModel.log("DDSTREAK \(reason) retry conv=\(c.id.suffix(6)) reason=missing")
                    try? await Task.sleep(for: .seconds(2))
                    let again = try await DYNativeIM.shared.sendTextReceipt(body, to: c.id, baseline: baseline)
                    receipt = again
                    state = await DYNativeIM.shared.deliveryState(c, clientID: receipt.clientID, text: body,
                                                                 since: receipt.sentAt, baseline: baseline, attempts: 4)
                }
                switch state {
                case .delivered: delivered += 1
                case .held, .missing: held += 1
                }
                DYLiveModel.log("DDSTREAK \(reason) delivery conv=\(c.id.suffix(6)) state=\(state.rawValue) server=\(receipt.serverID > 0)")
                // 中间隔一段时间再发下一个：连着发十几条是明显的机器行为
                try? await Task.sleep(for: .seconds(Int.random(in: Self.sendGap)))
            } catch {
                failed += 1
                DYLiveModel.log("DDSTREAK \(reason) fail conv=\(target.id.suffix(6)) \(error)")
                // 失败不重试：可能是风控提示，硬试只会更糟
            }
        }
        // 重新措辞：「发出去了」不等于「对方收到了」。只有对方可见的才算续上。
        var parts: [String] = []
        if delivered > 0 { parts.append("已确认送达 \(delivered) 个") }
        let unconfirmed = submitted - delivered
        if unconfirmed > 0 { parts.append("未确认 \(unconfirmed) 个（对方可能看不到）") }
        if skipped > 0 { parts.append("今天已聊过 \(skipped) 个") }
        if stranger > 0 { parts.append("待回复的陌生人会话 \(stranger) 个已跳过") }
        if retried > 0 { parts.append("补发过 \(retried) 次") }
        if failed > 0 { parts.append("失败 \(failed) 个") }
        lastResult = (submitted > 0 && delivered == 0 ? "续火花未成功：" : "") + (parts.isEmpty ? "没有需要续的会话" : parts.joined(separator: "，"))
        DYLiveModel.log("DDSTREAK \(reason) done submitted=\(submitted) delivered=\(delivered) held=\(held) retry=\(retried) skip=\(skipped) stranger=\(stranger) fail=\(failed) targets=\(targets.count)")
    }
}
