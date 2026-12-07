import Foundation

/// 性能对照实验开关（只在 DEBUG 生效）：DOUDUO_PERF_OFF=RING,AMBIENT,DANMAKU 关掉对应的逐帧工作，量 CPU 差多少
enum DDPerfExperiment {
    static func off(_ name: String) -> Bool {
        #if DEBUG
        return (ProcessInfo.processInfo.environment["DOUDUO_PERF_OFF"] ?? "").split(separator: ",").contains(Substring(name))
        #else
        return false
        #endif
    }

    /// 反向开关：DOUDUO_PERF_TRY=SIGNFREEZE,SIGNTINY 打开对应的省电改法，量和默认差多少
    static func on(_ name: String) -> Bool {
        #if DEBUG
        return (ProcessInfo.processInfo.environment["DOUDUO_PERF_TRY"] ?? "").split(separator: ",").contains(Substring(name))
        #else
        return false
        #endif
    }
}
