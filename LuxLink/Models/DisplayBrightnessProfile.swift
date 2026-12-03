import Foundation
import Observation

public struct DisplayBrightnessProfile: Codable, Equatable, Sendable {
    var mode: SyncMode = .synced
    var minimumBrightness = CalibrationPoint.minExternal
    var lastBrightness: Int?
    var points = CalibrationStore.defaultPoints
    var curveMode: CalibrationCurveMode = .smoothSpline
    var isInGroup = true
    var groupOffset = 0

    public init() {}

    func constrainedBrightness(_ brightness: Int) -> Int {
        brightness.clamped(to: minimumBrightness.clamped(to: CalibrationPoint.minExternal...100)...100)
    }

    func groupBrightness(for brightness: Int) -> Int {
        constrainedBrightness(brightness.clamped(to: -85...100) + groupOffset.clamped(to: -50...50))
    }

    func syncedBrightness(for brightness: Float) -> Int {
        let value = CalibrationStore.interpolatedBrightness(at: brightness, points: points, mode: curveMode)
        return constrainedBrightness(Int(value.rounded()))
    }

    func sanitized() -> Self {
        var result = self
        result.minimumBrightness = minimumBrightness.clamped(to: CalibrationPoint.minExternal...100)
        result.lastBrightness = lastBrightness.map(constrainedBrightness)
        result.groupOffset = groupOffset.clamped(to: -50...50)
        result.points = CalibrationStore.normalized(points)
        return result
    }
}

@Observable
final class DisplayProfileStore {
    private static let key = "LuxLink.displayProfiles.v1"
    private let defaults: UserDefaults
    private(set) var profiles: [String: DisplayBrightnessProfile]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        profiles = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([String: DisplayBrightnessProfile].self, from: $0) }?
            .mapValues { $0.sanitized() } ?? [:]
    }

    func profile(for key: String) -> DisplayBrightnessProfile? { profiles[key] }

    func set(_ profile: DisplayBrightnessProfile, for key: String) {
        let value = profile.sanitized()
        guard profiles[key] != value else { return }
        profiles[key] = value
        save()
    }

    func replace(_ profiles: [String: DisplayBrightnessProfile]) {
        self.profiles = profiles.mapValues { $0.sanitized() }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: Self.key)
        }
    }
}

enum GuidedCalibration {
    static let levels: [Float] = [0.20, 0.50, 0.80]

    static func anchors(for measurements: [Int]) -> [CalibrationPoint]? {
        guard measurements.count == levels.count else { return nil }
        var previous = CalibrationPoint.minExternal
        let measured = zip(levels, measurements).map { level, value in
            previous = value.clamped(to: previous...100)
            return CalibrationPoint(builtInBrightness: level, externalBrightness: previous)
        }
        return [CalibrationPoint(builtInBrightness: 0, externalBrightness: measured[0].externalBrightness)]
            + measured + [CalibrationPoint(builtInBrightness: 1, externalBrightness: previous)]
    }
}
