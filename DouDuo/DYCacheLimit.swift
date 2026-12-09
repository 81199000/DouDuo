import Foundation
import Synchronization
import WebKit

/// 缓存上限：视频缓存 + 图片 / 消息预览 + 网页数据（即「清理缓存」会清掉的那部分）合计不超过设定值。
/// 不含离线视频（用户主动保存的）和诊断日志。超出时依次回收：看过 / 最早的视频缓存 → 其余可再生的图片和网页缓存。
enum DYCacheLimit {
    static let key = "douduo_cache_limit_mb_v1"
    /// 单位 MB，0 = 不限制。最小 1 GB：单条视频缓存最大约 400 MB，再小会反复下了又删
    static let options = [1024, 2048, 5120, 10240, 0]
    static let defaultMB = 2048
    /// 定期检查间隔（秒）
    static let interval = 300

    static var storedMB: Int {
        UserDefaults.standard.object(forKey: key) as? Int ?? defaultMB
    }

    static var limitBytes: Int64? {
        let mb = storedMB
        return mb > 0 ? Int64(mb) << 20 : nil
    }

    /// 视频缓存自身的字节上限：与总上限相同，不限制时只受条数和单条大小约束
    static var videoBytes: Int {
        limitBytes.map { Int($0) } ?? Int.max
    }

    static func title(_ mb: Int) -> String {
        switch mb {
        case 0: "不限制"
        case let m where m % 1024 == 0: "\(m / 1024) GB"
        default: "\(mb) MB"
        }
    }

    /// 超出上限的字节数；不限制或没超返回 0
    nonisolated static func excess(used: Int64, limit: Int64?) -> Int64 {
        guard let limit else { return 0 }
        return max(0, used - limit)
    }

    private static let running = Mutex(false)

    /// 超限就回收到上限以内。重复调用安全：同一时间只跑一个。
    @MainActor
    static func enforce() async {
        guard let limit = limitBytes else { return }
        guard running.withLock({ busy in
            if busy { return false }
            busy = true
            return true
        }) else { return }
        defer { running.withLock { $0 = false } }

        func over() async -> Int64 {
            excess(used: (try? await DYStorageFiles.shared.cacheBytes()) ?? 0, limit: limit)
        }
        var need = await over()
        guard need > 0 else { return }
        let start = need

        await Task.detached(priority: .utility) { DYStreamStore.shared.trim(keepBytes: 0) }.value
        need = await over()
        if need > 0 {
            _ = await DYVideoCache.shared.shrink(freeing: need)
            need = await over()
        }
        if need > 0 {
            _ = await ImageCache.shared.clear()
            _ = await DYChatImageCache.shared.clear()
            _ = await DYChatSnapshotCache.shared.clear()
            URLCache.shared.removeAllCachedResponses()
            await WKWebsiteDataStore.default().removeData(
                ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
                modifiedSince: .distantPast
            )
            need = await over()
        }
        DYLiveModel.log("DDCACHE limit=\(limit >> 20)MB over=\(start >> 20)MB left=\(need >> 20)MB")
    }

    /// 启动后和之后每隔一段时间检查一次
    @MainActor
    static func startMonitoring() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(15))
            while !Task.isCancelled {
                await enforce()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }
}
