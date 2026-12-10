import Foundation

enum DYAutoPiP {
    static let storageKey = "douyin_auto_pip_v1"

    static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: storageKey)
    }

    static func shortVideoWantsAutomaticPiP(preference: Bool, cleanScreen _: Bool, isActive: Bool) -> Bool {
        isActive && preference
    }

    /// System PiP controls the AVPlayer audio track, including pause/resume.
    /// 离开 App 那一刻要求声音在 AVPlayer 上（见 bindsNativeAudio：自动画中画平时仍可交给引擎变速）。
    static func requiresNativeAudio(preference: Bool, cleanScreen: Bool) -> Bool {
        cleanScreen || preference
    }

    /// 绑定播放器时是否全程锁原生声音（不允许变速交给独立引擎）。
    /// 只有清屏模式全程锁；自动画中画只在离开 App 时把声音交回原生
    /// 前台长按加速照样不断声。
    static func bindsNativeAudio(preference: Bool, cleanScreen: Bool) -> Bool {
        cleanScreen
    }

    static func keepsPiPController(enabled: Bool, active: Bool, starting: Bool) -> Bool {
        enabled || active || starting
    }

    /// 播完后小窗怎么走：跟正常刷视频同一个设置。
    /// - 「自动连播」关：本条从头循环（小窗开不开都一样）。
    /// - 「自动连播」开：切下一条；小窗开着时先把系统画中画窗口交给下一条的画面层
    ///   （DYPiPHandoff），否则小窗还挂在上一条的画面上，画面、声音、当前条对不上（B256）。
    static func handsOffWindowOnEnd(autoNext: Bool, pictureInPictureWindowOpen: Bool) -> Bool {
        autoNext && pictureInPictureWindowOpen
    }
}
