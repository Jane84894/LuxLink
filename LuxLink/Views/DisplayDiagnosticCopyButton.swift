import AppKit
import SwiftUI

struct DisplayDiagnosticCopyButton: View {
    @State private var copySucceeded: Bool?
    @State private var copyAttempts = 0

    var body: some View {
        HStack(spacing: 8) {
            Button(action: copyReport) {
                Label(
                    copySucceeded == true ? L10n.text("已复制") : L10n.text("复制诊断报告"),
                    systemImage: copySucceeded == true ? "checkmark" : "doc.on.doc"
                )
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .help(L10n.text("报告包含近期调光事件，不含显示器名称或序列号"))

            if copySucceeded == false {
                Text(L10n.text("复制诊断报告失败"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: copyAttempts) {
            guard copySucceeded == true else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copySucceeded = nil
        }
    }

    private func copyReport() {
        let report = DisplayDiagnostics.shared.report()
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        copySucceeded = clipboard.setString(report, forType: .string)
        copyAttempts += 1
    }
}
