import AppKit
import CoreGraphics
import SwiftUI

struct GuidedCalibrationView: View {
    let engine: SyncEngine
    let selection: DisplayCalibrationSelection
    @Environment(\.dismiss) private var dismiss
    @State private var references = CalibrationReferencePanels()
    @State private var measurements: [Int] = []
    @State private var brightness = 50
    @State private var failed = false

    private var minimumBrightness: Int {
        max(engine.calibrationMinimum(for: selection.id), measurements.last ?? -85)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("双屏校准向导"))
                .font(.title2.weight(.semibold))
            Text(selection.name)
                .foregroundStyle(.secondary)
            if failed {
                Text(L10n.text("无法校准。请确认内置屏和外接屏都已启用，并使用扩展显示。"))
                HStack {
                    Spacer()
                    Button(L10n.text("完成")) { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                ProgressView(value: Double(measurements.count + 1), total: Double(GuidedCalibration.levels.count))
                    .accessibilityLabel(L10n.text("双屏校准向导"))
                Text(L10n.interpolate("第 {0} 步，共 {1} 步", measurements.count + 1, GuidedCalibration.levels.count))
                    .font(.subheadline.weight(.semibold))
                Text(L10n.text("调整外接屏亮度，直到两块屏幕上的灰白色块看起来一样亮。"))
                    .foregroundStyle(.secondary)
                HStack {
                    Slider(value: Binding(get: { Double(brightness) }, set: updateBrightness),
                           in: Double(min(minimumBrightness, 99))...100, step: 1)
                        .accessibilityLabel(L10n.text("外接屏亮度"))
                        .disabled(minimumBrightness == 100)
                    Text("\(brightness)%").monospacedDigit().frame(minWidth: 44, alignment: .trailing)
                }
                HStack {
                    Button(L10n.text("取消")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    if !measurements.isEmpty {
                        Button(L10n.text("上一步")) {
                            let last = measurements.removeLast()
                            prepareStep()
                            updateBrightness(Double(last))
                        }
                    }
                    Button(L10n.text(measurements.count + 1 == GuidedCalibration.levels.count ? "保存校准曲线" : "下一步"), action: recordStep)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.glassProminent)
                }
            }
        }
        .padding(24)
        .frame(width: 410)
        .onAppear(perform: start)
        .onDisappear {
            references.close()
            engine.finishGuidedCalibration(measurements: nil)
        }
        .onChange(of: engine.guidedCalibrationDisplayID) { previous, current in
            if previous == selection.id && current == nil { references.close(); dismiss() }
        }
    }

    private func start() {
        guard engine.beginGuidedCalibration(for: selection.id), references.show(on: selection.id) else {
            engine.finishGuidedCalibration(measurements: nil)
            failed = true
            return
        }
        prepareStep()
    }

    private func prepareStep() {
        guard let target = engine.prepareCalibrationLevel(GuidedCalibration.levels[measurements.count]) else {
            references.close()
            engine.finishGuidedCalibration(measurements: nil)
            failed = true
            return
        }
        updateBrightness(Double(target))
    }

    private func updateBrightness(_ value: Double) {
        brightness = max(minimumBrightness, Int(value.rounded()))
        engine.previewCalibrationBrightness(brightness)
    }

    private func recordStep() {
        measurements.append(brightness)
        if measurements.count < GuidedCalibration.levels.count {
            prepareStep()
        } else {
            references.close()
            failed = !engine.finishGuidedCalibration(measurements: measurements)
            if !failed { dismiss() }
        }
    }
}

@MainActor
private final class CalibrationReferencePanels {
    private var panels: [NSPanel] = []

    func show(on externalID: CGDirectDisplayID) -> Bool {
        let screens = NSScreen.screens
        guard let internalScreen = screens.first(where: { $0.displayID.map { CGDisplayIsBuiltin($0) != 0 } == true }),
              let external = screens.first(where: { $0.displayID == externalID }) else { return false }
        panels = [internalScreen, external].map { screen in
            let frame = screen.visibleFrame
            let width = min(frame.width * 0.48, 360)
            let height = min(frame.height * 0.20, 120)
            let rect = NSRect(x: frame.midX - width / 2, y: frame.minY + frame.height * 0.13,
                              width: width, height: height)
            let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.ignoresMouseEvents = true
            panel.level = .floating
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.contentView = NSHostingView(rootView: HStack(spacing: 0) {
                Color(.sRGB, white: 0.24, opacity: 1)
                Color(.sRGB, white: 0.55, opacity: 1)
                Color(.sRGB, white: 0.88, opacity: 1)
            })
            panel.orderFrontRegardless()
            return panel
        }
        return true
    }

    func close() {
        for panel in panels { panel.close() }
        panels.removeAll()
    }
}
