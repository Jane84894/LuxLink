import Foundation
import Testing
@testable import LuxLinkCore

@Suite("Display brightness profiles and hold")
@MainActor
struct DisplayBrightnessFeaturesTests {
    @Test func profilesStaySeparateAndSurviveReload() {
        let suite = "LuxLink.ProfileTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = DisplayProfileStore(defaults: defaults)
        var first = DisplayBrightnessProfile()
        first.mode = .manual
        first.groupOffset = -15
        first.minimumBrightness = 12
        first.lastBrightness = 45
        first.points = GuidedCalibration.anchors(for: [20, 45, 75])!
        profiles.set(first, for: "first")
        profiles.set(DisplayBrightnessProfile(), for: "second")
        let restored = DisplayProfileStore(defaults: defaults)
        #expect(restored.profile(for: "first") == first)
        #expect(restored.profile(for: "second")?.mode == .synced)
        #expect(first.groupBrightness(for: 20) == 12)
        #expect(first.groupBrightness(for: 60) == 45)
        #expect(first.syncedBrightness(for: 0.5) == 45)
    }

    @Test func calibrationBuildsMonotonicCurveAndRequiresEveryStep() {
        let points = GuidedCalibration.anchors(for: [25, 18, 81])!
        #expect(points.map(\.externalBrightness) == [25, 25, 25, 81, 81])
        #expect(points.first?.isEndpoint == true)
        #expect(points.last?.isEndpoint == true)
        #expect(GuidedCalibration.anchors(for: [25, 81]) == nil)
    }

    @Test func holdPreservesBrightnessAcrossChangesAndResumesCurrentCurve() {
        let suite = "LuxLink.HoldTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = SyncEngine(calibrationStore: CalibrationStore(userDefaults: defaults),
                                presetStore: PresetStore(userDefaults: defaults), userDefaults: defaults)
        engine.transitionSpeed = .off
        engine.syncMode = .synced
        engine.simulateBuiltInBrightnessForTesting(0.40)
        engine.pauseAutomaticDimming(minutes: 30)
        engine.simulateBuiltInBrightnessForTesting(0.72)
        #expect(engine.unifiedExternalBrightness == 40)
        #expect(engine.syncMode == .synced)
        #expect(engine.automaticHoldUntil != nil)
        engine.resumeAutomaticDimming()
        #expect(engine.unifiedExternalBrightness == 72)
        #expect(engine.automaticHoldUntil == nil)
    }

    @Test func holdExpiresAndRestoresScheduledBrightness() async throws {
        let suite = "LuxLink.HoldExpiryTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = SyncEngine(calibrationStore: CalibrationStore(userDefaults: defaults),
                                presetStore: PresetStore(userDefaults: defaults), userDefaults: defaults)
        engine.transitionSpeed = .off
        engine.schedule = BrightnessSchedule(dayBrightness: 62, nightBrightness: 62)
        engine.syncMode = .clock
        engine.setManualUnifiedBrightness(33)
        engine.pauseAutomaticDimming(for: 0.015)
        #expect(engine.unifiedExternalBrightness == 33)
        let deadline = ContinuousClock.now + .seconds(1)
        while engine.isAutomaticDimmingPaused && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!engine.isAutomaticDimmingPaused)
        #expect(engine.syncMode == .clock)
        #expect(engine.unifiedExternalBrightness == 62)
    }

    @Test func olderBackupDecodesWithoutProfiles() throws {
        let engine = SyncEngine()
        let data = try JSONEncoder().encode(engine.createConfigSnapshot())
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "displayProfiles")
        json.removeValue(forKey: "forceSoftwareDimming")
        let older = try JSONDecoder().decode(LuxLinkConfigSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(older.displayProfiles == nil)
        #expect(!older.forceSoftwareDimming)
    }
}

@Suite("Built-in-only display selection")
struct InternalOnlyDisplaySelectionTests {
    @Test func selectsAllAndOnlyActiveExternalDisplays() {
        #expect(DisplayTopologyService.internalOnlyTargets(active: [9, 1, 7], builtIn: [1], mirrored: []) == [9, 7])
    }

    @Test func doesNotDisconnectIfBuiltInIsNotActive() {
        #expect(DisplayTopologyService.internalOnlyTargets(active: [9], builtIn: [1], mirrored: []).isEmpty)
        #expect(DisplayTopologyService.internalOnlyTargets(active: [], builtIn: [1], mirrored: []).isEmpty)
    }

    @Test func doesNotDisconnectOnlyScreenOrMirroredLayouts() {
        #expect(DisplayTopologyService.internalOnlyTargets(active: [1], builtIn: [1], mirrored: []).isEmpty)
        #expect(DisplayTopologyService.internalOnlyTargets(active: [1, 9], builtIn: [1], mirrored: [9]).isEmpty)
    }
}

@Suite("External display recovery identity")
struct ExternalDisplayRecoveryIdentityTests {
    typealias Identity = DisplayTopologyService.RecoveryIdentity

    @Test func resolvesTheSameHardwareAfterItsDisplayIdentifierChanges() {
        let previous = Identity(uuid: "before", vendor: 25001, model: 12294, serial: 10)
        let current = Identity(uuid: "after", vendor: 25001, model: 12294, serial: 10)
        let other = Identity(uuid: "other", vendor: 25001, model: 12294, serial: 20)
        #expect(previous.match(in: [7: current, 8: other]) == 7)
        #expect(previous.match(in: [8: other]) == nil)
    }

    @Test func doesNotGuessBetweenSameModelDisplaysWithoutSerialNumbers() {
        let previous = Identity(uuid: nil, vendor: 25001, model: 12294, serial: 0)
        let a = Identity(uuid: "a", vendor: 25001, model: 12294, serial: 0)
        let b = Identity(uuid: "b", vendor: 25001, model: 12294, serial: 0)
        #expect(previous.match(in: [7: a, 8: b]) == nil)
        #expect(previous.match(in: [7: a]) == 7)
    }
}
