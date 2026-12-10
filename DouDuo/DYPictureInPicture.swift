import AVKit
import Combine
import UIKit

/// 自动连播时把开着的画中画窗口交给下一条：上一条播完先把系统控制器「停放」在这里（不关窗），
/// 下一条成为当前条、画面层就绪后接过来，把内容源换成自己的画面层——小窗画面跟着切，不断窗。
/// 几秒内没人接（下一条是图文 / 走 VLC / 列表到底还在加载）就关掉小窗，免得停在上一条的静止画面上。
@MainActor
enum DYPiPHandoff {
    private(set) static var pending: AVPictureInPictureController?
    private static var token = UUID()
    static let timeout: Duration = .seconds(4)

    static func park(_ controller: AVPictureInPictureController) {
        pending = controller
        let t = UUID()
        token = t
        Task { @MainActor in
            try? await Task.sleep(for: timeout)
            guard token == t, let c = pending else { return }
            pending = nil
            DYLiveModel.log("DDPIP handoff timeout → stop")
            c.stopPictureInPicture()
        }
    }

    static func take() -> AVPictureInPictureController? {
        defer { pending = nil; token = UUID() }
        return pending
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
        possibleObservation?.invalidate()
        possibleObservation = nil
        generation = UUID()
        controller = nil
        c.delegate = nil
        starting = false
        restoring = false
        if active { active = false }
        if canStart { canStart = false }
        DYPiPHandoff.park(c)
        DYLiveModel.log("DDPIP handoff park")
        return true
    }

    /// 成为当前条时接住上一条交过来的小窗：内容源换成本页画面层。返回是否接到了。
    @discardableResult
    func adoptHandedOffWindow() -> Bool {
        guard DYPiPHandoff.pending != nil, let layer else { return false }
        guard let c = DYPiPHandoff.take() else { return false }
        if let own = controller, own !== c { releaseController() }
        // 后台播放时本页画面层可能已摘掉 player（只留声音），小窗要画面：挂回去
        (layer.delegate as? PlayerUIView)?.reattachForPictureInPicture()
        c.contentSource = AVPictureInPictureController.ContentSource(playerLayer: layer)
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
        DYLiveModel.log("DDPIP handoff adopt active=\(active)")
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
        fallbackTask?.cancel()
        let previous = controller
        releaseController()
        if previous?.isPictureInPictureActive == true { previous?.stopPictureInPicture() }
        layer = nil
        enabled = false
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
        starting = false
        active = false
        #if DEBUG
        ddWrite("DDPIP stopped restoring=\(restoring)")
        #endif
        if !restoring, UIApplication.shared.applicationState == .background { onBackgroundClose?() }
        restoring = false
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
