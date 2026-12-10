import AVKit
import Combine
import UIKit

/// 自动连播时把开着的画中画窗口交给下一条。
/// 小窗始终留在「开小窗那一刻」的画面层上（host，那块层一直可见、系统已经接管它的显示），
/// 只把这块层挂的播放器换成下一条的——不换内容源：换到下一条自己的画面层会黑屏
/// （列表里非当前条是透明的，App 在后台也不重绘，B256 真机复测）。
/// 上一条播完先把控制器「停放」在这里，下一条成为当前条时接过去；几秒没人接（图文 / VLC / 还在加载）就关小窗。
@MainActor
enum DYPiPHandoff {
    private(set) static var pending: AVPictureInPictureController?
    /// 小窗实际显示的画面层所在视图（强引用：原来那页被列表回收后小窗也不能丢）
    private(set) static var host: PlayerUIView?
    /// host 原来自己的播放器：小窗结束后挂回去，那页还在列表里时画面不会是别人的
    private static var hostOwnPlayer: AVPlayer?
    private static var token = UUID()
    static let timeout: Duration = .seconds(4)

    static func park(_ controller: AVPictureInPictureController, hostIfNew: PlayerUIView?) {
        pending = controller
        if host == nil, let h = hostIfNew { host = h; hostOwnPlayer = h.playerLayer.player ?? h.detached }
        let t = UUID()
        token = t
        Task { @MainActor in
            try? await Task.sleep(for: timeout)
            guard token == t, let c = pending else { return }
            pending = nil
            DYLiveModel.log("DDPIP handoff timeout → stop")
            c.stopPictureInPicture()
            release()
        }
    }

    static func take() -> AVPictureInPictureController? {
        defer { pending = nil; token = UUID() }
        return pending
    }

    /// 小窗关了 / 回到 App：host 还给它原来那页（下次刷新时按自己的播放器挂回）
    static func release() {
        // 那页还在界面上才挂回它自己的播放器；已被列表回收的不动（它的播放器可能已回池给别的页用）
        if let h = host, h.window != nil, let own = hostOwnPlayer, h.detached == nil { h.playerLayer.player = own }
        host = nil
        hostOwnPlayer = nil
    }
}

@MainActor
final class DYPictureInPicture: NSObject, ObservableObject, @MainActor AVPictureInPictureControllerDelegate {
    @Published private(set) var active = false
    @Published private(set) var canStart = false
    let supported = AVPictureInPictureController.isPictureInPictureSupported()
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var generation = UUID()
    private weak var layer: AVPlayerLayer?
    private var enabled = false
    private var starting = false
    private var restoring = false
    private var fallbackTask: Task<Void, Never>?
    private var onBackgroundClose: (() -> Void)?
    private var onUnavailable: (() -> Void)?

    /// 这个控制器是上一条交过来的（小窗画面在别人的 host 层上）
    private var adopted = false
    var keepsVideoLayer: Bool { enabled || active || starting }
    /// 系统画中画窗口正开着（或正在打开）
    var windowOpen: Bool { active || starting }
    var keepsPlaybackOnExit: Bool {
        active || starting || (enabled && controller?.isPictureInPicturePossible == true && (layer?.player?.rate ?? 0) > 0)
    }

    func attach(to layer: AVPlayerLayer, enabled: Bool,
                onBackgroundClose: @escaping () -> Void,
                onUnavailable: @escaping () -> Void) {
        self.onBackgroundClose = onBackgroundClose
        self.onUnavailable = onUnavailable
        if self.layer !== layer {
            invalidate()
            self.layer = layer
        }
        // 上一条自动连播交过来的小窗：本页是当前条（enabled）时接住，不另建控制器。
        // 成为当前条那一刻 PlayerPage onChange(isActive) 也会接；哪边先到都行，接一次就清掉
        if enabled, DYPiPHandoff.pending != nil, controller == nil { self.enabled = enabled; _ = adoptHandedOffWindow() }
        if enabled, controller == nil, supported, DYPiPHandoff.pending == nil {
            controller = AVPictureInPictureController(playerLayer: layer)
            controller?.delegate = self
            let currentGeneration = generation
            possibleObservation = controller?.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, change in
                let possible = change.newValue ?? false
                Task { @MainActor [weak self] in
                    guard let self, self.generation == currentGeneration else { return }
                    self.canStart = possible
                }
            }
        }
        #if DEBUG
        if self.enabled != enabled {
            ddWrite("DDPIP enabled=\(enabled) controller=\(controller != nil) supported=\(AVPictureInPictureController.isPictureInPictureSupported()) ready=\(layer.isReadyForDisplay) rate=\(layer.player?.rate ?? -1)")
        }
        #endif
        self.enabled = enabled
        controller?.canStartPictureInPictureAutomaticallyFromInline = enabled
        if !enabled {
            fallbackTask?.cancel()
            if active || starting { controller?.stopPictureInPicture() }
        }
        // Disabling automatic start alone can leave an idle controller eligible.
        if !DYAutoPiP.keepsPiPController(enabled: enabled, active: active, starting: starting) {
            releaseController()
        }
    }

    /// 播完要自动连播且小窗开着：把控制器停放给下一条（不关小窗）。返回是否交出去了。
    func handOffWindow() -> Bool {
        guard let c = controller, active || starting else { return false }
        fallbackTask?.cancel()
        let host = adopted ? nil : (layer?.delegate as? PlayerUIView)
        adopted = false
        possibleObservation?.invalidate()
        possibleObservation = nil
        generation = UUID()
        controller = nil
        c.delegate = nil
        starting = false
        restoring = false
        if active { active = false }
        if canStart { canStart = false }
        DYPiPHandoff.park(c, hostIfNew: host)
        DYLiveModel.log("DDPIP handoff park host=\(DYPiPHandoff.host != nil)")
        return true
    }

    /// 成为当前条时接住上一条交过来的小窗：内容源换成本页画面层。返回是否接到了。
    @discardableResult
    func adoptHandedOffWindow() -> Bool {
        guard DYPiPHandoff.pending != nil, let layer else { return false }
        guard let c = DYPiPHandoff.take() else { return false }
        if let own = controller, own !== c { releaseController() }
        // 小窗留在 host 层上，只把 host 挂的播放器换成本页的（后台播放时本页层上的 player 可能被摘到 detached）
        let mine = (layer.delegate as? PlayerUIView)?.detached ?? layer.player
        if let host = DYPiPHandoff.host, let mine {
            host.playerLayer.player = mine
        } else {
            // 没有 host（不该发生）：退回换内容源
            c.contentSource = AVPictureInPictureController.ContentSource(playerLayer: layer)
        }
        let hostLayer = DYPiPHandoff.host?.playerLayer
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            DYLiveModel.log("DDPIP handoff +1s ready=\(hostLayer?.isReadyForDisplay ?? false) rate=\(mine?.rate ?? -1) pipActive=\(c.isPictureInPictureActive)")
        }
        adopted = true
        c.delegate = self
        controller = c
        let currentGeneration = generation
        possibleObservation = c.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, change in
            let possible = change.newValue ?? false
            Task { @MainActor [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.canStart = possible
            }
        }
        c.canStartPictureInPictureAutomaticallyFromInline = enabled
        starting = false
        restoring = false
        active = c.isPictureInPictureActive
        DYLiveModel.log("DDPIP handoff adopt active=\(active) host=\(DYPiPHandoff.host != nil) inWindow=\(DYPiPHandoff.host?.window != nil) player=\(mine != nil)")
        if !active, !enabled { releaseController() }
        return true
    }

    func didEnterBackground() {
        fallbackTask?.cancel()
        guard enabled else { return }
        // If iOS declines automatic PiP (for example, the system setting is
        // disabled), fall back to the normal pause policy instead of audio-only
        // playback. No delayed task may survive a return to the foreground.
        fallbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            guard let self, UIApplication.shared.applicationState == .background,
                  !self.active, !self.starting else { return }
            self.onUnavailable?()
        }
    }

    func returnToInline() {
        fallbackTask?.cancel()
        if active || starting {
            restoring = true
            controller?.stopPictureInPicture()
        }
    }

    func invalidate() {
        if active || adopted { DYLiveModel.log("DDPIP invalidate active=\(active) adopted=\(adopted)") }
        fallbackTask?.cancel()
        let previous = controller
        releaseController()
        if previous?.isPictureInPictureActive == true { previous?.stopPictureInPicture() }
        layer = nil
        enabled = false
        adopted = false
        starting = false
        restoring = false
        if active { active = false }
    }

    private func releaseController() {
        possibleObservation?.invalidate()
        possibleObservation = nil
        generation = UUID()
        if canStart { canStart = false }
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller?.delegate = nil
        controller = nil
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard self.controller === controller else { return }
        starting = true
        restoring = false
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard self.controller === controller else { return }
        starting = false
        active = true
        fallbackTask?.cancel()
        if !enabled { controller.stopPictureInPicture() }
        #if DEBUG
        ddWrite("DDPIP started")
        #endif
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        guard self.controller === controller else { return }
        starting = false
        active = false
        #if DEBUG
        ddWrite("DDPIP failed \(error.localizedDescription)")
        #endif
        if UIApplication.shared.applicationState == .background { onUnavailable?() }
        if !enabled { releaseController() }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        guard self.controller === controller else { return }
        DYLiveModel.log("DDPIP stopped restoring=\(restoring) adopted=\(adopted) bg=\(UIApplication.shared.applicationState == .background)")
        starting = false
        active = false
        #if DEBUG
        ddWrite("DDPIP stopped restoring=\(restoring)")
        #endif
        if !restoring, UIApplication.shared.applicationState == .background { onBackgroundClose?() }
        restoring = false
        // 接过来的控制器绑在别人的 host 层上：小窗一关就放掉，下次由本页按自己的画面层重建
        if adopted {
            adopted = false
            DYPiPHandoff.release()
            releaseController()
            return
        }
        if !DYAutoPiP.keepsPiPController(enabled: enabled, active: active, starting: starting) {
            releaseController()
        }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        guard self.controller === controller else { completionHandler(false); return }
        restoring = true
        // The same video page remains mounted in the same NavigationStack.
        completionHandler(true)
    }
}
