import SwiftUI

/// 「更多 → 设置 → 私信 → 自动续火花」
struct DYStreakSettingsScreen: View {
    @StateObject private var keeper = DYStreakKeeper.shared
    @State private var busy = false

    var body: some View {
        List {
            Section {
                DDSettingRow(icon: "flame.fill", tint: DDSettingTint.orange, title: "每日自动续火花",
                             subtitle: "回到 App 时检查，今天还没聊过的才发") {
                    Toggle("每日自动续火花", isOn: Binding(get: { keeper.enabled },
                                                       set: { keeper.setEnabled($0) }))
                        .labelsHidden().tint(Color(uiColor: .systemGreen))
                        .accessibilityIdentifier("settings.streak.enabled")
                }
                DDSettingRow(icon: "clock.fill", tint: DDSettingTint.gray, title: "每天几点之后") {
                    Picker("每天几点之后", selection: $keeper.hour) {
                        ForEach(0..<24, id: \.self) { Text("\($0) 点").tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("settings.streak.hour")
                }
                DDSettingRow(icon: "text.bubble.fill", tint: DDSettingTint.blue, title: "发什么") {
                    TextField("打个卡", text: $keeper.text)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 160)
                        .accessibilityIdentifier("settings.streak.text")
                }
                DDSettingRow(icon: "magnifyingglass.circle.fill", tint: DDSettingTint.green,
                             title: "自动找回有火花的会话",
                             subtitle: "不用逐个勾选，从私信缓存里挑带火花标记的单聊") {
                    Toggle("自动找回有火花的会话", isOn: $keeper.autoIncludeStreaked)
                        .labelsHidden().tint(Color(uiColor: .systemGreen))
                        .accessibilityIdentifier("settings.streak.autoInclude")
                }
            } header: { Text("自动续火花") } footer: {
                Text("火花要当天双方都发过消息才算续上。这里只在你勾选（或自动找回）的单聊里，"
                     + "发现今天还没发过消息时补一条；已经聊过的不会重复发，失败也不重试。"
                     + "自动发消息属于平台不鼓励的行为，频率过高可能触发验证或限制私信，请自己把握。")
            }

            Section {
                NavigationLink {
                    DYStreakTargetsScreen()
                } label: {
                    DDSettingRow(icon: "person.2.fill", tint: DDSettingTint.green, title: "要续的会话",
                                 subtitle: keeper.targets.isEmpty ? "还没有选" : "已选 \(keeper.targets.count) 个") {
                        EmptyView()
                    }
                }
                .accessibilityIdentifier("settings.streak.targets")
            } header: { Text("目标") }

            Section {
                Button {
                    guard !busy else { return }
                    busy = true
                    Task {
                        await keeper.runNow()
                        busy = false
                    }
                } label: {
                    HStack {
                        Text("立即续一次").foregroundStyle(.primary)
                        Spacer()
                        if busy { ProgressView() }
                    }
                }
                .disabled(busy || keeper.targets.isEmpty)
                .accessibilityIdentifier("settings.streak.run")
            } footer: {
                if let r = keeper.lastResult { Text(r) }
            }
        }
        .navigationTitle("自动续火花")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 勾选要自动续火花的会话。列表来自私信缓存（原生同步或网页读取落盘的那一份），
/// 带火花标记的排在最上面——但标记来自网页版 DOM，缓存空的设备要先打开一次「信息」才会出现。
struct DYStreakTargetsScreen: View {
    @StateObject private var keeper = DYStreakKeeper.shared
    @StateObject private var cache = DYMessageCache.shared
    @State private var query = ""

    /// 只做单聊：火花的语义是两个人之间连续聊天天数，群聊没有这一说。
    private var rows: [DYConversationRow] {
        let all = cache.snapshot.conversations.filter { $0.kind == 1 }
        let filtered = query.isEmpty ? all
            : all.filter { $0.name.localizedCaseInsensitiveContains(query) }
        // 有火花标记的优先（说明这个会话确实在续火花），其余保持原有时间倒序
        return filtered.filter { $0.streak != nil } + filtered.filter { $0.streak == nil }
    }

    private var withStreak: [DYConversationRow] {
        cache.snapshot.conversations.filter { $0.kind == 1 && $0.streak != nil }
    }

    var body: some View {
        List {
            if !withStreak.isEmpty {
                Section {
                    Button {
                        for row in withStreak {
                            let id = Self.rawID(row)
                            if !keeper.isTarget(id) { keeper.toggleTarget(id, name: row.name) }
                        }
                    } label: {
                        Text("把 \(withStreak.count) 个带火花的会话全部加入")
                    }
                    .accessibilityIdentifier("settings.streak.addAll")
                } footer: {
                    Text("火花标记来自网页版私信，是「当前确实在续」最可靠的依据；手动加入的会话不会因为标记消失而被移除。")
                }
            }

            Section {
                if rows.isEmpty {
                    Text(cache.snapshot.conversations.isEmpty
                         ? "还没有会话缓存，先去「信息」页打开一次私信"
                         : "没有匹配的会话")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    let id = Self.rawID(row)
                    Button {
                        keeper.toggleTarget(id, name: row.name)
                    } label: {
                        HStack(spacing: 12) {
                            CachedAsyncImage(url: row.avatar.flatMap(URL.init(string:))) { $0.resizable().scaledToFill() }
                                placeholder: { Color.secondary.opacity(0.2) }
                                .frame(width: 36, height: 36).clipShape(Circle())
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(row.name).font(.body).lineLimit(1)
                                    if let streak = row.streak { DYStreakBadge(streak: streak) }
                                }
                                if !row.preview.isEmpty {
                                    Text(row.preview).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Image(systemName: keeper.isTarget(id) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(keeper.isTarget(id) ? Color(uiColor: .systemGreen) : Color.secondary.opacity(0.4))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.streak.row.\(id.suffix(6))")
                }
            } header: {
                Text("会话")
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索会话")
        .navigationTitle("要续的会话")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 缓存里的行 id 带 `conversation:` 前缀，imapi 的会话 id 不带
    private static func rawID(_ row: DYConversationRow) -> String {
        row.id.hasPrefix("conversation:") ? String(row.id.dropFirst("conversation:".count)) : row.id
    }
}
