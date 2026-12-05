import ColorSync
import CoreFoundation
import CoreGraphics
import Foundation
import Observation

extension DisplayTopologyItem {
    var brightnessProfileKey: String {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
            return "display-\(CFUUIDCreateString(nil, uuid) as String)"
        }
        return "display-\(id)"
    }
}

@MainActor
@Observable
final class ExternalBrightnessGroup {
    @MainActor
    @Observable
    final class Display: Identifiable {
        let id: CGDirectDisplayID
        let name: String
        let profileKey: String
        let controller = DDCController()
        let visual = DisplayVisualController()
        var channel: Channel = .scanning
        var brightness: Int
        var manualAnchor: Float?
        var manualScheduleTarget: Int?
        var hasTarget: Bool
        var revision = 0
        var probeTimeout: Task<Void, Never>?

        enum Channel: Equatable { case scanning, hardware, software }

        init(item: DisplayTopologyItem, profile: DisplayBrightnessProfile?) {
            id = item.id
            name = item.name
            profileKey = item.brightnessProfileKey
            brightness = profile?.lastBrightness ?? 100
            hasTarget = profile?.lastBrightness != nil
        }
    }

    private let profiles: DisplayProfileStore
    private(set) var displays: [Display] = []

    init(profiles: DisplayProfileStore) { self.profiles = profiles }

    func profile(for display: Display) -> DisplayBrightnessProfile {
        profiles.profile(for: display.profileKey) ?? DisplayBrightnessProfile()
    }

    func refresh(items: [DisplayTopologyItem], primaryID: CGDirectDisplayID?, interval: TimeInterval,
                 builtIn: Float?, clock: Int, allowsAutomatic: Bool, forceSoftwareDimming: Bool) {
        let candidates = items.filter { !$0.isBuiltIn && !$0.isMirrored && $0.id != primaryID }
        let previous = displays
        displays = candidates.map { item in
            previous.first { $0.id == item.id && $0.profileKey == item.brightnessProfileKey }
                ?? Display(item: item, profile: profiles.profile(for: item.brightnessProfileKey))
        }
        for display in previous where !displays.contains(where: { $0 === display }) {
            invalidate(display)
        }
        for display in displays {
            if forceSoftwareDimming {
                invalidateProbe(display)
                display.channel = .software
                updateOverlay(display)
            } else {
                scan(display, interval: interval)
            }
        }
        if allowsAutomatic {
            applyAutomatic(builtIn: builtIn, clock: clock)
        }
    }

    func discardMissingDisplays(_ activeIDs: Set<CGDirectDisplayID>) {
        for display in displays where !activeIDs.contains(display.id) { invalidate(display) }
        displays.removeAll { !activeIDs.contains($0.id) }
    }

    func previewBrightness(_ brightness: Int, for display: Display, updateDisplay: Bool = true) {
        guard contains(display) else { return }
        let target = profile(for: display).constrainedBrightness(brightness)
        if updateDisplay {
            apply(target, to: display)
        } else {
            display.brightness = target
            display.hasTarget = true
        }
    }

    func suspend() {
        for display in displays { invalidate(display) }
    }

    func setWriteInterval(_ interval: TimeInterval) {
        for display in displays { display.controller.setMinimumWriteInterval(interval) }
    }

    func setBrightness(_ brightness: Int, for display: Display, builtIn: Float, clock: Int) {
        guard contains(display) else { return }
        display.manualAnchor = builtIn
        display.manualScheduleTarget = clock
        apply(profile(for: display).constrainedBrightness(brightness), to: display)
        var settings = profile(for: display)
        settings.lastBrightness = display.brightness
        profiles.set(settings, for: display.profileKey)
    }

    func configure(_ display: Display, builtIn: Float?, clock: Int, allowsAutomatic: Bool,
                   change: (inout DisplayBrightnessProfile) -> Void) {
        guard contains(display) else { return }
        var settings = profile(for: display)
        let previous = settings
        change(&settings)
        if previous.mode != .manual && settings.mode == .manual {
            settings.lastBrightness = display.brightness
        }
        profiles.set(settings, for: display.profileKey)
        if previous.mode != settings.mode {
            display.manualAnchor = nil
            display.manualScheduleTarget = nil
        }
        if allowsAutomatic {
            applyAutomatic(builtIn: builtIn, clock: clock)
        }
        if settings.minimumBrightness != previous.minimumBrightness {
            apply(settings.constrainedBrightness(display.brightness), to: display)
        }
    }

    func applyAutomatic(builtIn: Float?, clock: Int, resume: Bool = false) {
        for display in displays {
            let settings = profile(for: display)
            if resume {
                display.manualAnchor = nil
                display.manualScheduleTarget = nil
            }
            switch settings.mode {
            case .synced:
                guard let builtIn else { continue }
                if let anchor = display.manualAnchor, abs(anchor - builtIn) < 0.05 { continue }
                display.manualAnchor = nil
                apply(settings.syncedBrightness(for: builtIn), to: display)
            case .clock:
                if display.manualScheduleTarget == clock { continue }
                display.manualScheduleTarget = nil
                apply(settings.constrainedBrightness(clock), to: display)
            case .manual:
                break
            }
        }
    }

    func restoreProfiles(builtIn: Float?, clock: Int, allowsAutomatic: Bool) {
        for display in displays {
            let settings = profile(for: display)
            display.manualAnchor = nil
            display.manualScheduleTarget = nil
            if settings.mode == .manual, let brightness = settings.lastBrightness {
                apply(settings.constrainedBrightness(brightness), to: display)
            }
        }
        if allowsAutomatic { applyAutomatic(builtIn: builtIn, clock: clock) }
    }

    func applyGroup(_ brightness: Int, builtIn: Float, clock: Int) {
        for display in displays {
            let settings = profile(for: display)
            if settings.isInGroup {
                setBrightness(settings.groupBrightness(for: brightness), for: display, builtIn: builtIn, clock: clock)
            }
        }
    }

    private func contains(_ display: Display) -> Bool { displays.contains { $0 === display } }

    private func invalidate(_ display: Display) {
        invalidateProbe(display)
        display.visual.clearSoftwareBrightness()
    }

    private func invalidateProbe(_ display: Display) {
        display.revision += 1
        display.probeTimeout?.cancel()
        display.controller.invalidateConnection()
    }

    private func scan(_ display: Display, interval: TimeInterval) {
        display.revision += 1
        let revision = display.revision
        display.probeTimeout?.cancel()
        if display.channel != .software { display.channel = .scanning }
        display.probeTimeout = Task { @MainActor [weak self, weak display] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, let display, self.contains(display), display.revision == revision else { return }
            self.switchToSoftware(display)
        }
        display.controller.setMinimumWriteInterval(interval)
        display.controller.reconnectAndInspect(
            targetDisplayID: display.id,
            brightnessOnly: true,
            fallbackDisplayName: display.name,
            onBrightnessWriteFailure: { [weak self, weak display] in
                Task { @MainActor in
                    guard let self, let display, self.contains(display), display.revision == revision else { return }
                    self.switchToSoftware(display)
                }
            }
        ) { [weak self, weak display] info in
            Task { @MainActor in
                guard let self, let display, self.contains(display), display.revision == revision else { return }
                display.probeTimeout?.cancel()
                guard let info, info.displayID == display.id else {
                    self.switchToSoftware(display)
                    return
                }
                if !display.hasTarget, let read = info.initialBrightness {
                    display.brightness = read
                }
                self.takeOverHardware(display, revision: revision)
            }
        }
    }

    private func takeOverHardware(_ display: Display, revision: Int) {
        let brightness = display.brightness
        display.controller.resetWriteCache(for: DDCProtocol.vcpBrightness)
        display.controller.setBrightness(max(0, brightness)) { [weak self, weak display] ok, _ in
            Task { @MainActor in
                guard let self, let display, self.contains(display), display.revision == revision else { return }
                guard ok else {
                    self.switchToSoftware(display)
                    return
                }
                if brightness != display.brightness {
                    self.takeOverHardware(display, revision: revision)
                    return
                }
                display.channel = .hardware
                self.updateOverlay(display)
            }
        }
    }

    private func switchToSoftware(_ display: Display) {
        if display.channel != .software { DisplayDiagnostics.shared.record(.softwareFallback(active: true)) }
        display.channel = .software
        updateOverlay(display)
    }

    private func apply(_ value: Int, to display: Display) {
        let changed = value != display.brightness
        display.brightness = value
        display.hasTarget = true
        guard changed else { return }
        switch display.channel {
        case .scanning:
            break
        case .hardware:
            display.controller.setBrightness(max(0, value))
            updateOverlay(display)
        case .software:
            updateOverlay(display)
        }
    }

    private func updateOverlay(_ display: Display) {
        if display.channel == .hardware {
            display.visual.applyDimmingOpacity(displayID: display.id, opacity: Double(max(0, -display.brightness)) / 100)
        } else {
            display.visual.applySoftwareBrightness(
                displayID: display.id, brightness: max(0, display.brightness), subZeroDimming: Double(max(0, -display.brightness))
            )
        }
    }
}
