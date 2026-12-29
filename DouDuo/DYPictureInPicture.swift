import AVKit
import Combine
import UIKit

/// 「更多」里的画中画按钮：当前正在看的那一页登记自己的开关，滑走 / 关页就撤掉
@MainActor @Observable final class DYPiPControl {
    static let shared = DYPiPControl()
    static let moreIdentifier = "douyin.quick.pip"
    private(set) var open = false
    @ObservationIgnored private var owner: UUID?
    @ObservationIgnored private var action: (() -> Void)?

    func bind(_ id: UUID, action: @escaping () -> Void) { owner = id; self.action = action }
    func unbind(_ id: UUID) {
        guard owner == id else { return }
        owner = nil; action = nil
    }
    func setOpen(_ on: Bool) { if open != on { open = on } }
    func toggle() {
        guard let action else {
            DYActionHUD.show("当前内容不支持画中画", icon: "pip.exit")
            return
        }
        action()
    }
    var moreItem: DYConceptMoreItem {
        DYConceptMoreItem(id: Self.moreIdentifier, title: "画中画", icon: open ? "pip.exit" : "pip.enter", isOn: open) {
            DYPiPControl.shared.toggle()
        }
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
    /// 用户从「更多」手动开的小窗：没开「自动画中画」也保留，直到关窗 / 滑走
    private var manual = false
    private var enteredBackground = false
    private var manualTask: Task<Void, Never>?
    private var onManualStop: (() -> Void)?
    private var onManualFail: (() -> Void)?
    private var wanted: Bool { enabled || manual }

    var keepsVideoLayer: Bool { wanted || active || starting }
    /// 系统画中画窗口正开着（或正在打开）
    var windowOpen: Bool { active || starting }
    var keepsPlaybackOnExit: Bool {
        active || starting || (wanted && controller?.isPictureInPicturePossible == true && (layer?.player?.rate ?? 0) > 0)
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
        if enabled { makeController(layer) }
        #if DEBUG
        if self.enabled != enabled {
            ddWrite("DDPIP enabled=\(enabled) controller=\(controller != nil) supported=\(AVPictureInPictureController.isPictureInPictureSupported()) ready=\(layer.isReadyForDisplay) rate=\(layer.player?.rate ?? -1)")
        }
        #endif
        self.enabled = enabled
        controller?.canStartPictureInPictureAutomaticallyFromInline = wanted
        if !wanted {
            fallbackTask?.cancel()
            if active || starting { controller?.stopPictureInPicture() }
        }
        // Disabling automatic start alone can leave an idle controller eligible.
        if !DYAutoPiP.keepsPiPController(enabled: wanted, active: active, starting: starting) {
            releaseController()
        }
    }

    private func makeController(_ layer: AVPlayerLayer) {
        guard controller == nil, supported else { return }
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

    /// 手动开小窗。控制器刚建好时系统还没准备好，最多等 3 秒
    func startManually(onStop: @escaping () -> Void, onFail: @escaping () -> Void) {
        guard supported, let layer, !windowOpen else { onFail(); return }
        manual = true
        enteredBackground = false
        onManualStop = onStop
        onManualFail = onFail
        makeController(layer)
        manualTask?.cancel()
        manualTask = Task { [weak self] in
            for _ in 0..<30 {
                guard let self, !Task.isCancelled, self.manual else { return }
                if self.windowOpen { return }
                // 控制器刚建好时「可以开」会先亮一下又缩回去，那一下启动会落空且不回调：没真正打开就接着试
                if let c = self.controller, c.isPictureInPicturePossible { c.startPictureInPicture() }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            self?.failManual()
        }
    }

    /// 用户再点一次「画中画」：收回小窗，页面接着放
    func stopWindow() { controller?.stopPictureInPicture() }

    /// 滑走 / 被别的页面盖住：收掉手动开的小窗，不再通知这一页
    func endManual() {
        guard manual else { return }
        clearManual()
        if windowOpen { controller?.stopPictureInPicture() }
        else if !enabled { releaseController() }
    }

    private func clearManual() {
        manual = false
        manualTask?.cancel(); manualTask = nil
        onManualStop = nil
        onManualFail = nil
    }

    private func failManual() {
        guard manual else { return }
        let report = onManualFail
        clearManual()
        if !enabled { releaseController() }
        report?()
    }

    func didEnterBackground() {
        enteredBackground = true
        fallbackTask?.cancel()
        guard wanted else { return }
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
        let cameBack = enteredBackground
        enteredBackground = false
        // 只是拉了下控制中心 / 通知：手动开的小窗留着
        if manual, !cameBack { return }
        if active || starting {
            restoring = true
            controller?.stopPictureInPicture()
        }
    }

    func invalidate() {
        fallbackTask?.cancel()
        clearManual()
        let previous = controller
        releaseController()
        if previous?.isPictureInPictureActive == true { previous?.stopPictureInPicture() }
        layer = nil
        // 两个回调捕获了整页（含 @State 播放器）：拆页时一起丢，否则页面拆了播放器也放不掉
        onBackgroundClose = nil
        onUnavailable = nil
        enabled = false
        starting = false
        restoring = false
        if active { active = false; DYPiPControl.shared.setOpen(false) }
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
        DYPiPControl.shared.setOpen(true)
        fallbackTask?.cancel()
        // 小窗里播到片尾不自动暂停：暂停那一下系统小窗会亮出大播放键（B256）。
        // 播完由页面 / DYPiPChain 决定循环还是换片，都会马上接着放
        layer?.player?.actionAtItemEnd = .none
        if !wanted { controller.stopPictureInPicture() }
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
        failManual()
        if !enabled { releaseController() }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        guard self.controller === controller else { return }
        if layer?.player?.actionAtItemEnd == AVPlayer.ActionAtItemEnd.none { layer?.player?.actionAtItemEnd = .pause }
        starting = false
        active = false
        DYPiPControl.shared.setOpen(false)
        #if DEBUG
        ddWrite("DDPIP stopped restoring=\(restoring)")
        #endif
        if !restoring, UIApplication.shared.applicationState == .background { onBackgroundClose?() }
        // 人还在 App 里关的小窗：页面接着放
        if manual, UIApplication.shared.applicationState == .active { onManualStop?() }
        clearManual()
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
