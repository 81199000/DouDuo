import Foundation
import Testing

@Suite("短视频自动画中画偏好")
struct DYAutoPiPTests {
    @Test func missingKeyIsOff() {
        let defaults = UserDefaults(suiteName: "DYAutoPiPTests.missing")!
        defaults.removePersistentDomain(forName: "DYAutoPiPTests.missing")
        #expect(DYAutoPiP.enabled(in: defaults) == false)
    }

    @Test func preferenceOffDisablesPiPInEveryShortVideoPresentation() {
        for cleanScreen in [false, true] {
            #expect(!DYAutoPiP.shortVideoWantsAutomaticPiP(preference: false, cleanScreen: cleanScreen, isActive: true))
        }
    }

    @Test func preferenceOnAllowsPiPOnlyForActiveShortVideo() {
        for cleanScreen in [false, true] {
            #expect(DYAutoPiP.shortVideoWantsAutomaticPiP(preference: true, cleanScreen: cleanScreen, isActive: true))
            #expect(!DYAutoPiP.shortVideoWantsAutomaticPiP(preference: true, cleanScreen: cleanScreen, isActive: false))
        }
    }

    @Test func inactivePageNeverWantsPiP() {
        #expect(DYAutoPiP.shortVideoWantsAutomaticPiP(preference: true, cleanScreen: true, isActive: false) == false)
    }

    @Test func turningThePreferenceOffDropsTheIdleController() {
        #expect(DYAutoPiP.keepsPiPController(enabled: false, active: false, starting: false) == false)
        #expect(DYAutoPiP.keepsPiPController(enabled: true, active: false, starting: false))
    }

    @Test func turningThePreferenceOffKeepsAWindowThatIsAlreadyOpenUntilItStops() {
        #expect(DYAutoPiP.keepsPiPController(enabled: false, active: true, starting: false))
        #expect(DYAutoPiP.keepsPiPController(enabled: false, active: false, starting: true))
    }

    @Test func preferencePersistsAcrossDefaultsInstances() {
        let suite = "DYAutoPiPTests.persistence"
        let first = UserDefaults(suiteName: suite)!
        defer { first.removePersistentDomain(forName: suite) }
        first.removePersistentDomain(forName: suite)
        first.set(true, forKey: DYAutoPiP.storageKey)
        #expect(DYAutoPiP.enabled(in: UserDefaults(suiteName: suite)!))
        first.set(false, forKey: DYAutoPiP.storageKey)
        #expect(!DYAutoPiP.enabled(in: UserDefaults(suiteName: suite)!))
    }
    @Test func piPUsesNativeAudioEvenAfterChangingSpeed() {
        #expect(DYAutoPiP.requiresNativeAudio(preference: true, cleanScreen: false))
        #expect(DYAutoPiP.requiresNativeAudio(preference: false, cleanScreen: true))
        #expect(DYAutoPiP.requiresNativeAudio(preference: true, cleanScreen: true))
        #expect(!DYAutoPiP.requiresNativeAudio(preference: false, cleanScreen: false))
    }

    @Test func pipFollowsTheAutoNextSetting() {
        // 自动连播开 + 小窗开着：把窗口交给下一条
        #expect(DYAutoPiP.handsOffWindowOnEnd(autoNext: true, pictureInPictureWindowOpen: true))
        // 自动连播开、没开小窗：照常切，不用交窗口
        #expect(!DYAutoPiP.handsOffWindowOnEnd(autoNext: true, pictureInPictureWindowOpen: false))
        // 自动连播关：本条循环，小窗开不开都不交
        #expect(!DYAutoPiP.handsOffWindowOnEnd(autoNext: false, pictureInPictureWindowOpen: true))
        #expect(!DYAutoPiP.handsOffWindowOnEnd(autoNext: false, pictureInPictureWindowOpen: false))
    }
}
