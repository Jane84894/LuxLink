import AppKit
import Foundation
import Testing
@testable import LuxLinkCore

@Suite("Native brightness key interception")
@MainActor
struct NativeBrightnessKeyTests {
    @Test("Consumes only handled brightness presses, repeats and their releases")
    func interceptBrightnessEvents() {
        let monitor = SubZeroHotkeyMonitor(onStepDown: {}, onStepUp: {})
        var targets: [Float] = []
        monitor.onNativeBrightnessKey = { key, fine in
            targets.append(key.nextBrightness(from: 0.5, fine: fine))
            return key == .up
        }

        #expect(!monitor.interceptBrightnessEvent(event(2, state: 0x0B00)))
        #expect(!monitor.interceptBrightnessEvent(event(0, state: 0x0A00)))
        #expect(!monitor.interceptBrightnessEvent(event(3, state: 0x0A00, modifiers: .option)))
        #expect(!monitor.interceptBrightnessEvent(event(3, state: 0x0A00)))
        #expect(!monitor.interceptBrightnessEvent(event(3, state: 0x0B00)))
        #expect(monitor.interceptBrightnessEvent(event(2, state: 0x0A00)))
        #expect(monitor.interceptBrightnessEvent(event(2, state: 0x0A01, modifiers: [.option, .shift])))
        #expect(monitor.interceptBrightnessEvent(event(2, state: 0x0B00)))
        #expect(targets == [0.4375, 0.5625, 0.515625])
    }

    @Test("Clamps native key steps to the hardware range")
    func clampBrightnessSteps() {
        #expect(BrightnessMediaKey.down.nextBrightness(from: 0.02, fine: false) == 0)
        #expect(BrightnessMediaKey.up.nextBrightness(from: 0.99, fine: true) == 1)
    }

    private func event(_ key: Int, state: Int, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: modifiers,
            timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
            data1: (key << 16) | state, data2: -1
        )!
    }
}

@Suite("CalibrationStore Tests")
struct CalibrationStoreTests {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "com.local.LuxLinkTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("Defaults to linear endpoints [0.0 -> 0] and [1.0 -> 100]")
    func defaultEndpoints() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalibrationStore(userDefaults: defaults, storageKey: "test.points")
        #expect(store.points.count == 2)
        #expect(store.interpolatedExternalBrightness(for: 0.0) == 0)
        #expect(store.interpolatedExternalBrightness(for: 0.5) == 50)
        #expect(store.interpolatedExternalBrightness(for: 1.0) == 100)
    }

    @Test("Piecewise linear interpolation across multi-point curve with clamping and rounding")
    func piecewiseLinearInterpolation() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalibrationStore(userDefaults: defaults, storageKey: "test.points")
        store.curveMode = .linear
        store.addOrUpdatePoint(builtInBrightness: 0.5, externalBrightness: 80)

        #expect(store.interpolatedExternalBrightness(for: 0.25) == 40)
        #expect(store.interpolatedExternalBrightness(for: 0.75) == 90)
        // Below 0 extrapolates into sub-zero dimming; beyond [-0.85, 1.0] clamps safely
        #expect(store.interpolatedExternalBrightness(for: -0.2) == -20)
        #expect(store.interpolatedExternalBrightness(for: -1.2) == -85)
        #expect(store.interpolatedExternalBrightness(for: 1.4) == 100)
    }

    @Test("Near-duplicate built-in brightness updates existing anchor instead of duplicating")
    func updateNearbyAnchor() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalibrationStore(userDefaults: defaults, storageKey: "test.points")
        store.addOrUpdatePoint(builtInBrightness: 0.50, externalBrightness: 70)
        store.addOrUpdatePoint(builtInBrightness: 0.51, externalBrightness: 75)

        #expect(store.points.count == 3)
        #expect(store.points[1].externalBrightness == 75)
    }

    @Test("Endpoints cannot be deleted while middle points can, and reset restores defaults")
    func deleteAndReset() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalibrationStore(userDefaults: defaults, storageKey: "test.points")
        store.addOrUpdatePoint(builtInBrightness: 0.4, externalBrightness: 60)
        #expect(store.points.count == 3)

        let firstID = store.points[0].id
        let midID = store.points[1].id
        store.removePoint(id: firstID)
        #expect(store.points.count == 3)

        store.removePoint(id: midID)
        #expect(store.points.count == 2)

        store.addOrUpdatePoint(builtInBrightness: 0.3, externalBrightness: 55)
        store.resetToDefault()
        #expect(store.points.count == 2)
        #expect(store.points[0].externalBrightness == 0)
        #expect(store.points[1].externalBrightness == 100)
    }

    @Test("Persists calibration points via UserDefaults JSON encoding")
    func persistenceRoundTrip() {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store1 = CalibrationStore(userDefaults: defaults, storageKey: "test.points")
        store1.addOrUpdatePoint(builtInBrightness: 0.0, externalBrightness: 12)
        store1.addOrUpdatePoint(builtInBrightness: 0.6, externalBrightness: 82)

        let store2 = CalibrationStore(userDefaults: defaults, storageKey: "test.points")
        #expect(store2.points.count == 3)
        #expect(store2.points[0].externalBrightness == 12)
        #expect(store2.points[1].externalBrightness == 82)
        #expect(store2.points[2].externalBrightness == 100)
    }
}

@Suite("DDCProtocol Tests")
struct DDCProtocolTests {
    @Test("Builds valid Set VCP and Get VCP packets across VCP codes")
    func buildPackets() {
        let setBrightness = DDCProtocol.makeSetVCPPacket(vcpCode: 0x10, value: 89)
        #expect(Array(setBrightness.prefix(5)) == [0x84, 0x03, 0x10, 0x00, 0x59])
        #expect(setBrightness[5] == 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x59)

        let setInput = DDCProtocol.makeSetVCPPacket(vcpCode: 0x60, value: 0x11)
        #expect(Array(setInput.prefix(5)) == [0x84, 0x03, 0x60, 0x00, 0x11])
        #expect(setInput[5] == 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x60 ^ 0x00 ^ 0x11)

        let getContrast = DDCProtocol.makeGetVCPPacket(vcpCode: 0x12)
        #expect(Array(getContrast.prefix(3)) == [0x82, 0x01, 0x12])
        #expect(getContrast[3] == 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x12)
    }

    @Test("Parses valid VCP reply and rejects null message, unsupported result code, or corrupted checksum")
    func parseVCPReply() {
        let validReply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x59, 0x99]
        #expect(DDCProtocol.parseVCPReply(validReply, expectedCode: 0x10) == VCPValue(current: 89, maximum: 100))

        let nullMessage: [UInt8] = [0x6E, 0x80, 0xBE, 0x6E, 0x80, 0xBE, 0x6E, 0x80, 0xBE, 0x6E, 0x80]
        #expect(DDCProtocol.parseVCPReply(nullMessage, expectedCode: 0x10) == nil)

        // Unsupported VCP result code 0x01 (observed for 0x8D on Mi Monitor)
        let unsupportedReply: [UInt8] = [0x6E, 0x88, 0x02, 0x01, 0x8D, 0x01, 0xFF, 0xFF, 0x00, 0x00, 0x39]
        #expect(DDCProtocol.parseVCPReply(unsupportedReply, expectedCode: 0x8D) == nil)
        #expect(DDCProtocol.decodeVCPReply(unsupportedReply, expectedCode: 0x8D) == .unsupported)
        var corruptedRejection = unsupportedReply
        corruptedRejection[10] ^= 0x01
        #expect(DDCProtocol.decodeVCPReply(corruptedRejection, expectedCode: 0x8D) == nil)

        var corrupted = validReply
        corrupted[10] ^= 0x01
        #expect(DDCProtocol.parseVCPReply(corrupted, expectedCode: 0x10) == nil)
        #expect(DDCProtocol.parseVCPReply(validReply, expectedCode: 0x12) == nil)
    }

    @Test("Extracts monitor name from raw 128-byte EDID descriptor")
    func parseEDIDProductName() {
        var edid = [UInt8](repeating: 0, count: 128)
        edid[54] = 0x00; edid[55] = 0x00; edid[56] = 0x00; edid[57] = 0xFC; edid[58] = 0x00
        for (i, b) in Array("Mi Monitor\n  ".utf8).prefix(13).enumerated() {
            edid[59 + i] = b
        }
        #expect(DDCProtocol.parseProductName(fromEDID: Data(edid)) == "Mi Monitor")
    }
}

@Suite("DDCWriteThrottler Tests")
struct DDCWriteThrottlerTests {
    @Test("Throttles rapid writes per VCP code to 90ms window and coalesces trailing value")
    func throttlePerVCPCode() {
        var throttler = DDCMultiWriteThrottleState(minimumInterval: 0.09)

        #expect(throttler.submit(vcpCode: 0x10, targetValue: 30, now: 10.00) == .executeNow(vcpCode: 0x10, value: 30))

        // Inside 90ms window, even a different VCP code shares the single I2C bus window
        let d2 = throttler.submit(vcpCode: 0x12, targetValue: 75, now: 10.03)
        if case .scheduleTrailing(let delay) = d2 {
            #expect(abs(delay - 0.06) < 0.001)
        } else {
            Issue.record("Expected scheduleTrailing inside global I2C bus throttle window")
        }

        // Another brightness change queues alongside contrast
        #expect(throttler.submit(vcpCode: 0x10, targetValue: 55, now: 10.05) == .coalescedIntoPending)

        // When trailing timer fires, pops one pending VCP write and reschedules remaining if needed
        let first = throttler.popNextPending(now: 10.09)
        #expect(first != nil)
        let second = throttler.popNextPending(now: 10.18)
        #expect(second != nil)
        #expect(throttler.popNextPending(now: 10.27) == nil)
    }

    @Test("Deduplicates identical VCP values and clears cache on reset")
    func deduplicateAndReset() {
        var throttler = DDCMultiWriteThrottleState(minimumInterval: 0.09)
        #expect(throttler.submit(vcpCode: 0x10, targetValue: 50, now: 1.0) == .executeNow(vcpCode: 0x10, value: 50))
        #expect(throttler.submit(vcpCode: 0x10, targetValue: 50, now: 1.2) == .skipDuplicate)
        #expect(throttler.submit(vcpCode: 0x12, targetValue: 50, now: 1.3) == .executeNow(vcpCode: 0x12, value: 50))

        throttler.resetAll()
        #expect(throttler.submit(vcpCode: 0x10, targetValue: 50, now: 1.5) == .executeNow(vcpCode: 0x10, value: 50))
    }

    @Test("A recovery write starts the shared DDC throttle interval")
    func recoveryWriteStartsThrottle() {
        var throttler = DDCMultiWriteThrottleState(minimumInterval: 0.09)
        throttler.syncKnownValue(42, for: DDCProtocol.vcpBrightness, writtenAt: 10)

        let decision = throttler.submit(vcpCode: DDCProtocol.vcpContrast, targetValue: 55, now: 10.03)
        if case .scheduleTrailing(let delay) = decision {
            #expect(abs(delay - 0.06) < 0.001)
        } else {
            Issue.record("Expected the contrast write to wait for the recovery write's cooldown")
        }
    }
}

@Suite("Schedule & Gamma Tests")
struct ScheduleAndGammaTests {
    @Test("Clock schedule smoothly interpolates daytime, dusk, night, and dawn targets")
    func clockScheduleInterpolation() {
        let schedule = BrightnessSchedule(
            dayStartMinute: 8 * 60,     // 08:00
            nightStartMinute: 20 * 60,  // 20:00
            transitionMinutes: 60,
            dayBrightness: 80,
            nightBrightness: 20,
            dayContrast: 85,
            nightContrast: 65
        )

        // Midday 12:00 -> full daytime
        let midday = schedule.evaluate(minuteOfDay: 12 * 60)
        #expect(midday.brightness == 80)
        #expect(midday.contrast == 85)

        // Midnight 01:00 -> full night
        let midnight = schedule.evaluate(minuteOfDay: 1 * 60)
        #expect(midnight.brightness == 20)
        #expect(midnight.contrast == 65)

        // Mid-dusk transition 20:30 (halfway between 20:00 and 21:00)
        let dusk = schedule.evaluate(minuteOfDay: 20 * 60 + 30)
        #expect(dusk.brightness == 50)
        #expect(dusk.contrast == 75)

        // Mid-dawn transition 07:30 (halfway between 07:00 and 08:00)
        let dawn = schedule.evaluate(minuteOfDay: 7 * 60 + 30)
        #expect(dawn.brightness == 50)
        #expect(dawn.contrast == 75)
    }

    @Test("Software brightness starts unfiltered, dims across zero, and stays visible at minimum")
    func softwareBrightnessOpacity() {
        let full = DisplayVisualController.softwareDimmingOpacity(brightness: 100, subZeroDimming: 0)
        let middle = DisplayVisualController.softwareDimmingOpacity(brightness: 50, subZeroDimming: 0)
        let zero = DisplayVisualController.softwareDimmingOpacity(brightness: 0, subZeroDimming: 0)
        let belowZero = DisplayVisualController.softwareDimmingOpacity(brightness: 0, subZeroDimming: 1)
        let minimum = DisplayVisualController.softwareDimmingOpacity(brightness: 0, subZeroDimming: 85)

        #expect(full == 0)
        #expect(full < middle && middle < zero)
        #expect(zero < belowZero && belowZero < minimum)
        #expect(minimum < 1)
    }

    @Test("Gamma formula computes safe sub-zero dimming and warm night-mode RGB caps")
    func gammaFormulaCalculation() {
        let identity = GammaAdjustmentFormula.compute(subZeroDimming: 0, nightModeWarmth: 0)
        #expect(abs(identity.redMax - 1.0) < 0.001)
        #expect(abs(identity.greenMax - 1.0) < 0.001)
        #expect(abs(identity.blueMax - 1.0) < 0.001)

        // 50% sub-zero dimming + 100% night warmth lowers luminance and cuts blue more than red
        let dimmedWarm = GammaAdjustmentFormula.compute(subZeroDimming: 50, nightModeWarmth: 100)
        #expect(dimmedWarm.redMax > dimmedWarm.greenMax)
        #expect(dimmedWarm.greenMax > dimmedWarm.blueMax)
        #expect(dimmedWarm.redMax >= 0.08)
        #expect(dimmedWarm.blueMax >= 0.05)
    }
}

@Suite("PresetStore & SyncEngine Tests")
struct PresetAndSyncEngineTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "com.local.LuxLinkTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    @Test("PresetStore ships built-in presets and persists custom presets")
    func presetLifecycle() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PresetStore(userDefaults: defaults, storageKey: "test.presets")
        #expect(store.presets.count >= 3)

        let custom = DisplayPreset(
            name: "编程专注",
            syncMode: .manual,
            externalBrightness: 68,
            contrast: 80,
            volume: 40,
            subZeroDimming: 10,
            nightModeEnabled: false,
            nightModeWarmth: 30
        )
        store.savePreset(custom)
        #expect(store.presets.contains(where: { $0.name == "编程专注" }))

        let reloaded = PresetStore(userDefaults: defaults, storageKey: "test.presets")
        #expect(reloaded.presets.first(where: { $0.name == "编程专注" })?.externalBrightness == 68)

        reloaded.deletePreset(id: custom.id)
        #expect(!reloaded.presets.contains(where: { $0.name == "编程专注" }))
    }

    @Test("Manual preview prevents immediate overwrite until recorded or resumed")
    @MainActor
    func manualPreviewAndRecord() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalibrationStore(userDefaults: defaults, storageKey: "points")
        let presets = PresetStore(userDefaults: defaults, storageKey: "presets")
        let engine = SyncEngine(calibrationStore: store, presetStore: presets)

        engine.setSliderEditing(true)
        engine.setManualExternalBrightness(88)
        #expect(engine.isDraggingExternalSlider == true)
        #expect(engine.hasManualPreviewAdjustment == true)
        #expect(engine.externalBrightness == 88)

        engine.setSliderEditing(false)
        engine.setManualExternalBrightness(88)
        #expect(engine.isDraggingExternalSlider == false)
        #expect(engine.hasManualPreviewAdjustment == true)

        engine.recordCurrentCalibrationPoint()
        #expect(engine.hasManualPreviewAdjustment == false)
        #expect(store.points.count == 3)
        #expect(store.points[1].externalBrightness == 88)

        engine.setManualExternalBrightness(70)
        #expect(engine.hasManualPreviewAdjustment == true)
        engine.resumeAutoSyncFromPreview()
        #expect(engine.hasManualPreviewAdjustment == false)
    }

    @Test("Applying preset updates engine settings and mode")
    @MainActor
    func applyPresetUpdatesEngine() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalibrationStore(userDefaults: defaults, storageKey: "points")
        let presets = PresetStore(userDefaults: defaults, storageKey: "presets")
        let engine = SyncEngine(calibrationStore: store, presetStore: presets)

        let nightPreset = presets.presets.first { $0.name == "夜间护眼" }!
        engine.applyPreset(nightPreset)

        #expect(engine.syncMode == nightPreset.syncMode)
        #expect(engine.externalBrightness == nightPreset.externalBrightness)
        #expect(engine.externalContrast == nightPreset.contrast)
        #expect(engine.subZeroDimming == nightPreset.subZeroDimming)
        #expect(engine.isNightModeEnabled == nightPreset.nightModeEnabled)

        // Enabling Night Mode when warmth was 0 automatically adopts a sensible default warmth
        engine.nightModeWarmth = 0
        engine.isNightModeEnabled = false
        engine.isNightModeEnabled = true
        #expect(engine.nightModeWarmth == 55)
    }
}

@Suite("Smooth Transition & Spline Curve Tests")
struct TransitionAndSplineTests {
    @Test("Monotone cubic spline passes strictly through all anchors without overshoot")
    func monotoneCubicSplineProperties() {
        let suite = "com.local.LuxLinkTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalibrationStore(userDefaults: defaults, storageKey: "spline.points")
        store.curveMode = .smoothSpline
        store.applyCurvePreset(.softShadows) // [0->5, 0.25->14, 0.50->32, 0.75->62, 1.0->100]

        // Exact anchor hit
        #expect(store.interpolatedExternalBrightness(for: 0.0) == 5)
        #expect(store.interpolatedExternalBrightness(for: 0.25) == 14)
        #expect(store.interpolatedExternalBrightness(for: 0.50) == 32)
        #expect(store.interpolatedExternalBrightness(for: 0.75) == 62)
        #expect(store.interpolatedExternalBrightness(for: 1.0) == 100)

        // Strict monotonicity across dense samples (never dips or overshoots)
        var previous = -1
        for step in 0...100 {
            let x = Float(step) / 100.0
            let y = store.interpolatedExternalBrightness(for: x)
            #expect(y >= previous)
            #expect(y >= 5 && y <= 100)
            previous = y
        }

        // Sampled curve points for UI plotting return 51 smooth samples covering 0...100%
        let samples = store.sampledCurvePoints(steps: 50)
        #expect(samples.count == 51)
        #expect(abs(samples.first!.x - 0.0) < 0.001)
        #expect(abs(samples.last!.x - 100.0) < 0.001)
    }

    @Test("Easing ramp interpolates smoothly and retargets mid-flight from current animated value")
    func brightnessRampEasingAndRetargeting() {
        var ramp = BrightnessRampState()
        ramp.start(from: 20, to: 80, now: 10.0, duration: 0.5, easing: .easeInOut)

        // At t = 0 -> 20
        let s0 = ramp.sample(at: 10.0)
        #expect(abs(s0.value - 20.0) < 0.01)
        #expect(s0.isFinished == false)

        // At t = 0.125s (progress=0.25): easeInOut(0.25) = 3*(0.0625) - 2*(0.015625) = 0.15625 -> gentler than linear 0.25!
        let sQuarter = ramp.sample(at: 10.125)
        #expect(sQuarter.value > 20.0 && sQuarter.value < 35.0) // 20 + 60*0.15625 = 29.375

        // Midpoint t = 0.25s -> 50.0
        let sMid = ramp.sample(at: 10.25)
        #expect(abs(sMid.value - 50.0) < 0.01)

        // Re-target mid-flight at t = 0.25s from current value (50.0) down to 30.0
        ramp.start(from: sMid.value, to: 30.0, now: 10.25, duration: 0.4, easing: .easeOut)
        let sAfterRetarget = ramp.sample(at: 10.25)
        #expect(abs(sAfterRetarget.value - 50.0) < 0.01)

        let sDone = ramp.sample(at: 10.65)
        #expect(abs(sDone.value - 30.0) < 0.01)
        #expect(sDone.isFinished == true)
    }
}

@Suite("Sub-Zero Calibration & Stepping Tests")
struct SubZeroCalibrationTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "com.local.LuxLinkTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    @Test("CalibrationStore supports negative sub-zero calibration points and spline interpolation")
    func negativeCalibrationDomain() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalibrationStore(userDefaults: defaults, storageKey: "subzero.points")
        store.curveMode = .linear

        // Default [0 -> 0, 1.0 -> 100] extrapolates seamlessly below 0 down to [-0.85 -> -85]
        #expect(store.interpolatedExternalBrightness(for: -0.25) == -25)
        #expect(store.interpolatedExternalBrightness(for: -0.85) == -85)

        // Calibrating monotonic sub-zero points: builtIn -0.30 -> -60, 0.0 -> -30, 0.10 -> -20
        store.addOrUpdatePoint(builtInBrightness: -0.30, externalBrightness: -60)
        store.addOrUpdatePoint(builtInBrightness: 0.0, externalBrightness: -30)
        store.addOrUpdatePoint(builtInBrightness: 0.10, externalBrightness: -20)

        #expect(store.interpolatedExternalBrightness(for: 0.10) == -20)
        #expect(store.interpolatedExternalBrightness(for: 0.0) == -30)
        #expect(store.interpolatedExternalBrightness(for: -0.30) == -60)

        // Monotone spline across negative and positive domains stays monotonic and passes through anchors
        store.curveMode = .smoothSpline
        #expect(store.interpolatedExternalBrightness(for: -0.30) == -60)
        #expect(store.interpolatedExternalBrightness(for: 0.0) == -30)
        #expect(store.interpolatedExternalBrightness(for: 0.10) == -20)
        #expect(store.interpolatedExternalBrightness(for: 1.0) == 100)

        var prev = -100
        for step in stride(from: -85, through: 100, by: 5) {
            let x = Float(step) / 100.0
            let y = store.interpolatedExternalBrightness(for: x)
            #expect(y >= prev)
            #expect(y >= -85 && y <= 100)
            prev = y
        }
    }

    @Test("SyncEngine unified brightness splits hardware/subzero and steps below zero when at 0%")
    @MainActor
    func unifiedSubZeroSteppingAndRecording() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalibrationStore(userDefaults: defaults, storageKey: "subzero.points")
        let presets = PresetStore(userDefaults: defaults, storageKey: "subzero.presets")
        let engine = SyncEngine(calibrationStore: store, presetStore: presets)

        // Manual unified brightness < 0 drives hardware to 0 and subZeroDimming to |val|
        engine.setManualUnifiedBrightness(-35)
        #expect(engine.unifiedExternalBrightness == -35)
        #expect(engine.externalBrightness == 0)
        #expect(engine.subZeroDimming == 35)

        engine.setManualUnifiedBrightness(42)
        #expect(engine.unifiedExternalBrightness == 42)
        #expect(engine.externalBrightness == 42)
        #expect(engine.subZeroDimming == 0)

        // Simulate built-in reaching 0.0 and pressing brightness down again
        engine.syncMode = .synced
        engine.transitionSpeed = .off
        engine.simulateBuiltInBrightnessForTesting(0.0)
        #expect(engine.effectiveBuiltInBrightness == 0.0)

        engine.stepBrightnessDown()
        #expect(engine.effectiveBuiltInBrightness < 0.0)
        #expect(engine.unifiedExternalBrightness < 0)
        #expect(engine.subZeroDimming > 0)

        // Calibrate at current sub-zero point
        engine.setManualUnifiedBrightness(-55)
        engine.recordCurrentCalibrationPoint()
        #expect(store.points.contains(where: { $0.builtInBrightness < 0 && $0.externalBrightness == -55 }))

        // Stepping back up restores effective built-in toward 0.0 and exits software dimming
        engine.stepBrightnessUp()
        #expect(engine.effectiveBuiltInBrightness == 0.0)
        #expect(engine.subZeroDimming == 0)
    }

    @Test("An extended display stays adjustable without DDC and keeps its target when DDC returns")
    @MainActor
    func softwareBrightnessConnection() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = SyncEngine(
            calibrationStore: CalibrationStore(userDefaults: defaults),
            presetStore: PresetStore(userDefaults: defaults),
            userDefaults: defaults
        )
        engine.syncMode = .manual
        engine.transitionSpeed = .off
        engine.isDualScreenOSDEnabled = false

        let builtIn = DisplayTopologyItem(id: 600, name: "Built-in", isBuiltIn: true, isMain: true,
                                          isMirrored: false, currentModeID: nil, availableModes: [])
        let mirrored = DisplayTopologyItem(id: 601, name: "Mirror", isBuiltIn: false, isMain: false,
                                            isMirrored: true, currentModeID: nil, availableModes: [])
        let external = DisplayTopologyItem(id: 602, name: "Extended", isBuiltIn: false, isMain: false,
                                            isMirrored: false, currentModeID: nil, availableModes: [])
        let hardware = ExternalDisplayInfo(displayID: external.id, name: external.name, isHDMIConverter: false,
                                           chipAddress: 0x37, supportsDDCRead: true, initialBrightness: 20)

        engine.updateExternalConnection(nil, topology: [builtIn, mirrored])
        #expect(!engine.canAdjustExternalBrightness)
        engine.updateExternalConnection(nil, topology: [builtIn, mirrored, external])
        #expect(engine.canAdjustExternalBrightness)
        #expect(engine.softwareBrightnessDisplay == external)
        #expect(engine.unifiedExternalBrightness == 100)

        engine.syncMode = .synced
        engine.simulateBuiltInBrightnessForTesting(0.45)
        #expect(engine.unifiedExternalBrightness == 45)

        engine.schedule = BrightnessSchedule(dayBrightness: 58, nightBrightness: 58)
        engine.syncMode = .clock
        #expect(engine.unifiedExternalBrightness == 58)

        engine.syncMode = .manual
        engine.setManualUnifiedBrightness(67)
        engine.updateExternalConnection(hardware, topology: [builtIn, mirrored, external], restoredBrightness: 67)
        #expect(engine.connectedDisplay == hardware)
        #expect(engine.softwareBrightnessDisplay == nil)
        #expect(engine.unifiedExternalBrightness == 67)

        engine.updateExternalConnection(hardware, topology: [builtIn, mirrored, external])
        #expect(engine.unifiedExternalBrightness == 20)
        engine.setManualUnifiedBrightness(67)
        engine.updateExternalConnection(nil, topology: [builtIn, mirrored, external])
        #expect(engine.softwareBrightnessDisplay == external)
        #expect(engine.unifiedExternalBrightness == 67)
        engine.updateExternalConnection(nil, topology: [builtIn])
        #expect(!engine.canAdjustExternalBrightness)

        engine.subZeroDimming = 10
        let restarted = SyncEngine(userDefaults: defaults)
        restarted.updateExternalConnection(nil, topology: [builtIn, external])
        #expect(restarted.unifiedExternalBrightness == -10)
        #expect(restarted.externalBrightness == 0)
    }

    @Test("A saved software dimming preference takes priority over a healthy DDC connection")
    @MainActor
    func forceSoftwareDimmingWithHealthyDDC() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "LuxLink.forceSoftwareDimming.v1")
        let engine = SyncEngine(calibrationStore: CalibrationStore(userDefaults: defaults),
                                presetStore: PresetStore(userDefaults: defaults), userDefaults: defaults)
        engine.syncMode = .manual
        engine.transitionSpeed = .off
        engine.isDualScreenOSDEnabled = false
        let display = DisplayTopologyItem(id: 603, name: "Extended", isBuiltIn: false, isMain: false,
                                          isMirrored: false, currentModeID: nil, availableModes: [])
        let ddc = ExternalDisplayInfo(displayID: display.id, name: display.name, isHDMIConverter: false,
                                       chipAddress: 0x37, supportsDDCRead: true, supportsVolume: true, initialBrightness: 20)

        engine.updateExternalConnection(ddc, topology: [display])
        #expect(engine.softwareBrightnessDisplay == display)
        #expect(engine.connectedDisplay?.supportsVolume == true)
        engine.setManualUnifiedBrightness(63)
        engine.updateExternalConnection(ddc, topology: [display])
        #expect(engine.unifiedExternalBrightness == 63)
    }

    @Test("Dual-screen OSD state formats hardware and sub-zero progress cleanly")
    @MainActor
    func dualScreenOSDStateAndToggle() {
        let hw = OSDItemState(title: "Mi Monitor", isBuiltIn: false, brightnessPercent: 64)
        #expect(hw.isSubZero == false)
        #expect(abs(hw.progress - 0.64) < 0.001)
        #expect(hw.valueText == "64%")

        let sub = OSDItemState(title: "Mi Monitor", isBuiltIn: false, brightnessPercent: -34)
        #expect(sub.isSubZero == true)
        #expect(abs(sub.progress - (34.0 / 85.0)) < 0.001)
        #expect(sub.valueText == "-34%")

        let suite = "com.local.LuxLinkTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CalibrationStore(userDefaults: defaults, storageKey: "osd.points")
        let presets = PresetStore(userDefaults: defaults, storageKey: "osd.presets")
        let engine = SyncEngine(calibrationStore: store, presetStore: presets, userDefaults: defaults)
        #expect(engine.isDualScreenOSDEnabled == true)
        engine.isDualScreenOSDEnabled = false
        #expect(engine.isDualScreenOSDEnabled == false)
    }

    @Test("Menu bar configuration supports simplified defaults, toggling, reordering, and self-healing")
    func menuBarConfigurationOperations() throws {
        var config = MenuBarConfiguration.preset(.simplified)
        #expect(config.isVisible(.modePicker) == true)
        #expect(config.isVisible(.externalBrightness) == true)
        #expect(config.isVisible(.nightMode) == false)
        #expect(config.components.count == MenuBarComponentID.allCases.count)

        config.setVisible(true, for: .nightMode)
        #expect(config.isVisible(.nightMode) == true)

        let originalFirst = config.components[0].id
        let originalSecond = config.components[1].id
        config.moveComponent(originalSecond, direction: -1)
        #expect(config.components[0].id == originalSecond)
        #expect(config.components[1].id == originalFirst)

        // Decoding a partial subset self-heals all known components
        let partialJSON = #"{"components":[{"id":"externalBrightness","isVisible":true}]}"#
        let decoded = try JSONDecoder().decode(MenuBarConfiguration.self, from: Data(partialJSON.utf8))
        #expect(decoded.components.first?.id == .externalBrightness)
        #expect(decoded.components.count == MenuBarComponentID.allCases.count)
    }

    @Test("SyncEngine exports and imports full configuration snapshots cleanly")
    @MainActor
    func configSnapshotRoundTrip() throws {
        let suiteA = "com.local.LuxLinkTests.export.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        defaultsA.removePersistentDomain(forName: suiteA)
        defer { defaultsA.removePersistentDomain(forName: suiteA) }

        let storeA = CalibrationStore(userDefaults: defaultsA, storageKey: "cfg.points")
        let presetsA = PresetStore(userDefaults: defaultsA, storageKey: "cfg.presets")
        let engineA = SyncEngine(calibrationStore: storeA, presetStore: presetsA, userDefaults: defaultsA)

        engineA.pollingIntervalMs = 225
        engineA.ddcWriteIntervalMs = 110
        engineA.osdHideDelaySeconds = 2.4
        engineA.suppressSystemOSDWhenActive = false
        engineA.forceSoftwareDimming = true
        engineA.subZeroStepPercent = 8
        engineA.setMenuBarComponent(.nightMode, visible: true)
        engineA.setMenuBarComponent(.quickActions, visible: false)
        engineA.addCustomCalibrationPoint(builtInPercent: 30, externalPercent: 44)
        engineA.saveAllConfiguration()
        #expect(engineA.lastSavedConfigDate != nil)

        let data = try engineA.exportConfigJSON()

        let suiteB = "com.local.LuxLinkTests.import.\(UUID().uuidString)"
        let defaultsB = UserDefaults(suiteName: suiteB)!
        defaultsB.removePersistentDomain(forName: suiteB)
        defer { defaultsB.removePersistentDomain(forName: suiteB) }

        let storeB = CalibrationStore(userDefaults: defaultsB, storageKey: "cfg.points")
        let presetsB = PresetStore(userDefaults: defaultsB, storageKey: "cfg.presets")
        let engineB = SyncEngine(calibrationStore: storeB, presetStore: presetsB, userDefaults: defaultsB)

        try engineB.importConfigJSON(data)
        #expect(engineB.pollingIntervalMs == 225)
        #expect(engineB.ddcWriteIntervalMs == 110)
        #expect(abs(engineB.osdHideDelaySeconds - 2.4) < 0.01)
        #expect(engineB.suppressSystemOSDWhenActive == false)
        #expect(engineB.forceSoftwareDimming)
        #expect(SyncEngine(userDefaults: defaultsB).forceSoftwareDimming)
        #expect(engineB.subZeroStepPercent == 8)
        #expect(engineB.menuBarConfiguration.isVisible(.nightMode) == true)
        #expect(engineB.menuBarConfiguration.isVisible(.quickActions) == false)
        #expect(engineB.calibrationStore.interpolatedExternalBrightness(for: 0.30) == 44)
    }
}


struct MenuBarPanelHeightTests {
    @Test func compactAndTallMenusFollowTheMeasuredContent() {
        let compact = MenuBarPanelHeight(content: 320, screen: 900)
        let taller = MenuBarPanelHeight(content: 642, screen: 900)
        #expect(compact.height == 320 && !compact.needsScroll)
        #expect(taller.height == 642 && !taller.needsScroll)
    }

    @Test func scrollingStartsOnlyBeyondTheUsableScreenHeight() {
        let exact = MenuBarPanelHeight(content: 570, screen: 600)
        let longer = MenuBarPanelHeight(content: 571, screen: 600)
        #expect(exact.height == 570 && !exact.needsScroll)
        #expect(longer.height == 570 && longer.needsScroll)
    }
}

struct InputSourceVisibilityTests {
    @Test func hidesAndRestoresIndividualPortsInTheirOriginalOrder() {
        var settings = InputSourceVisibility()
        let initial = settings.visibleOptions
        settings.setVisible(false, for: .usbC)
        #expect(!settings.isVisible(.usbC))
        #expect(settings.visibleOptions == initial.filter { $0 != .usbC })
        let reloaded = InputSourceVisibility(hiddenCodes: settings.hiddenCodes)
        #expect(reloaded == settings)
        settings.setVisible(true, for: .usbC)
        #expect(settings.visibleOptions == initial)
    }

    @Test func acceptsEmptyListsOfVisiblePortsAndIgnoresUnknownCodes() {
        let sources = InputSourceOption.allCases.map { Int($0.rawValue) }
        let none = InputSourceVisibility(hiddenCodes: sources + [0, 999, -1])
        #expect(none.visibleOptions.isEmpty)
        #expect(none.hiddenCodes == sources.sorted())
    }
}
