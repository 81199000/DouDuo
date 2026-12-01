import Foundation

/// 推荐镜像：从局域网中继拉另一台手机上官方 App 刷到的推荐流。
/// 中继只给作品 id 和基础信息，详情（播放档位、点赞态）用网页详情接口补全；补不到就用中继自带的数据。
enum DYFeedMirror {
    static let enabledKey = "douyin_feed_mirror_v1"
    static let urlKey = "douyin_feed_mirror_url_v1"
    static let cursorKey = "douyin_feed_mirror_cursor_v1"
    static let defaultURL = "http://192.168.10.107:18899"

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static var baseURL: String {
        let s = (UserDefaults.standard.string(forKey: urlKey) ?? "").trimmingCharacters(in: .whitespaces)
        // 旧默认端口被局域网里别的服务占了，存过旧默认值的一律换成新默认
        return s.isEmpty || s == "http://192.168.10.107:8899" ? defaultURL : s
    }

    private struct Page: Decodable {
        let items: [Item]
        let cursor: Int
        let hasMore: Bool
        enum CodingKeys: String, CodingKey { case items, cursor, hasMore = "has_more" }
    }

    private struct Item: Decodable {
        let id: String
        let desc: String?
        let author: Author?
        let stats: Stats?
        let video: Video?
        let music: Music?
        struct Author: Decodable { let nickname: String?; let uid: String?; let secUid: String?; let avatar: [String]?
            enum CodingKeys: String, CodingKey { case nickname, uid, secUid = "sec_uid", avatar } }
        struct Stats: Decodable { let digg: Int?; let comment: Int?; let share: Int?; let collect: Int? }
        struct Video: Decodable { let durationMs: Double?; let width: Double?; let height: Double?; let play: [String]?; let cover: [String]?
            enum CodingKeys: String, CodingKey { case durationMs = "duration_ms", width, height, play, cover } }
        struct Music: Decodable { let title: String? }

        var fallback: DYAweme? {
            guard let play = video?.play?.first else { return nil }
            let a = author
            let s = stats
            let obj: [String: Any?] = [
                "id": id, "desc": desc ?? "",
                "width": video?.width ?? 0, "height": video?.height ?? 0,
                "duration": (video?.durationMs ?? 0) / 1000,
                "play": play, "cover": video?.cover?.first, "images": [String](),
                "author": ["name": a?.nickname ?? "", "avatar": a?.avatar?.first, "secUid": a?.secUid, "uid": a?.uid] as [String: Any?],
                "stats": ["digg": s?.digg ?? 0, "comment": s?.comment ?? 0, "collect": s?.collect ?? 0, "share": s?.share ?? 0],
                "music": music?.title ?? "",
            ]
            let clean = obj.compactMapValues { v -> Any? in
                if let d = v as? [String: Any?] { return d.compactMapValues { $0 } }
                return v
            }
            guard let data = try? JSONSerialization.data(withJSONObject: clean) else { return nil }
            return try? JSONDecoder().decode(DYAweme.self, from: data)
        }
    }

    /// 拉一页；cursor 记在本地，下次接着往后拉，不重复。
    static func fetch(bridge: DouyinBridge, count: Int = 10) async throws -> (items: [DYAweme], hasMore: Bool) {
        let cursor = UserDefaults.standard.integer(forKey: cursorKey)
        guard let url = URL(string: "\(baseURL)/feed?cursor=\(cursor)&count=\(count)") else { throw DYError.bad("镜像地址无效") }
        // 中继没货时会等手机补货（最多 12 秒），超时要比它长
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 16)
        req.httpMethod = "GET"
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw DYError.blocked("镜像中继不可用") }
        let page = try JSONDecoder().decode(Page.self, from: data)
        UserDefaults.standard.set(page.cursor, forKey: cursorKey)

        // 并发补详情，保持中继给的顺序
        let items = page.items
        let resolved: [DYAweme?] = await withTaskGroup(of: (Int, DYAweme?).self) { g in
            for (i, it) in items.enumerated() {
                g.addTask {
                    if let a = try? await bridge.awemeDetail(it.id) { return (i, a) }
                    return (i, it.fallback)
                }
            }
            var out = [DYAweme?](repeating: nil, count: items.count)
            for await (i, a) in g { out[i] = a }
            return out
        }
        let list = resolved.compactMap { $0 }
        DYLiveModel.log("DDMIRROR cursor=\(cursor)->\(page.cursor) got=\(items.count) ok=\(list.count)")
        await MainActor.run { Heartbeat.shared.start() }
        return (list, page.hasMore)
    }

    /// 跟播心跳：每秒把正在播的作品和进度报给中继，另一台手机照着播同一条。
    /// 「在播」按进度有没有往前走判断，暂停、卡住、切后台都算没在播；切后台时定时器停，中继几秒收不到就让手机停。
    @MainActor final class Heartbeat {
        static let shared = Heartbeat()
        private var timer: Timer?
        private var lastID = ""
        private var lastTime = -1.0

        func start() {
            guard timer == nil else { return }
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                Task { @MainActor in Heartbeat.shared.tick() }
            }
        }

        private func tick() {
            guard DYFeedMirror.enabled else { timer?.invalidate(); timer = nil; return }
            let id = DDNowPlaying.id
            let t = DDNowPlaying.time
            let playing = !id.isEmpty && id == lastID && t.isFinite && lastTime >= 0 && abs(t - lastTime) > 0.05
            lastID = id; lastTime = t.isFinite ? t : -1
            guard let url = URL(string: "\(DYFeedMirror.baseURL)/watch") else { return }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["id": id, "pos": t.isFinite ? t : 0, "playing": playing])
            URLSession.shared.dataTask(with: req).resume()
        }
    }
}
