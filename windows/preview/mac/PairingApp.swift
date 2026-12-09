import AppKit
import SwiftUI

private struct PairingOffer: Decodable, Equatable {
    let window: String
    let id: String
    let code: String
    let peer: String
    let expires: Double
}
private struct PairedPeer: Decodable { let peer: String }

@MainActor final class PairingModel: ObservableObject {
    @Published var addresses: [String] = []
    @Published var macIP = UserDefaults.standard.string(forKey: "autoMacIP") ?? ""
    @Published var busy = false
    @Published var running = false
    @Published var listening = false
    @Published var status = "选择本机的局域网地址。"
    @Published var secondsLeft = 0
    @Published var peer: String?
    @Published var unlinkConfirmation = false
    @Published fileprivate var pending: PairingOffer?
    private var directory: URL?
    private var daemon: Process?
    private var daemonPipe: Pipe?
    private var windowID = ""
    private var expires: Double = 0
    private var pairAfterLaunch = false
    private var approvedID: String?
    private var pairedThisWindow = false
    private var previousPeerWrite: Date?
    nonisolated private static let paths = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    init() { refreshAddresses() }

    func refreshAddresses() {
        let child = Process(), pipe = Pipe()
        child.executableURL = URL(filePath: "/usr/sbin/ifconfig")
        child.standardOutput = pipe
        do { try child.run() } catch { return }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        let lines = output.split(separator: "\n").compactMap { line -> String? in
            let f = line.split(whereSeparator: \.isWhitespace)
            guard f.first == "inet", f.count > 1 else { return nil }
            let ip = String(f[1])
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4 else { return nil }
            switch (parts[0], parts[1]) {
            case (10, _), (192, 168), (172, 16...31): return ip
            default: return nil
            }
        }
        addresses = Array(Set(lines)).sorted()
        if !addresses.contains(macIP) { macIP = addresses.first ?? "" }
    }

    func start(pair: Bool) {
        guard !busy, !running, addresses.contains(macIP),
              let resources = Bundle.main.resourceURL else { return }
        let chosenIP = macIP
        pairAfterLaunch = pair
        busy = true
        status = "正在准备 Mac 端联动…"
        Task.detached {
            let child = Process(), pipe = Pipe()
            child.executableURL = URL(filePath: "/usr/bin/env")
            child.arguments = ["python3", "-B", resources.appending(path: "mac/prepare-auto.py").path, chosenIP]
            child.environment = ["PATH": Self.paths, "HOME": NSHomeDirectory()]
            child.standardOutput = pipe
            child.standardError = pipe
            let summary: String
            let ok: Bool
            do {
                try child.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                child.waitUntilExit()
                summary = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                ok = child.terminationStatus == 0
            } catch { summary = error.localizedDescription; ok = false }
            await self.launch(summary, ok: ok, address: chosenIP, resources: resources)
        }
    }

    private func launch(_ summary: String, ok: Bool, address: String, resources: URL) {
        busy = false
        guard ok, summary.hasPrefix("/") else {
            status = "准备失败：\(summary.prefix(280))"
            return
        }
        let dir = URL(filePath: summary)
        directory = dir
        cancelPairing()
        readPeer()
        let child = Process(), pipe = Pipe()
        child.executableURL = URL(filePath: "/usr/bin/env")
        child.arguments = [
            "python3", "-B", resources.appending(path: "mac/bridge.py").path,
            "--bind", address, "--port", "47381",
            "--cert", dir.appending(path: "cert.pem").path,
            "--key", dir.appending(path: "key.pem").path,
            "--pairing-dir", dir.path,
            "--exit-with-parent"
        ]
        child.environment = ["PATH": Self.paths, "HOME": NSHomeDirectory()]
        child.standardOutput = pipe
        child.standardError = pipe
        status = "正在启动接收端…"
        pipe.fileHandleForReading.readabilityHandler = { [weak self] fd in
            let data = fd.availableData
            if data.isEmpty { fd.readabilityHandler = nil; return }
            let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                guard let self else { return }
                if output.contains("bridge listening") {
                    self.listening = true
                    self.status = "接收端已启动。"
                    if self.pairAfterLaunch { self.openPairing() }
                } else if !output.isEmpty { self.status = String(output.prefix(350)) }
            }
        }
        child.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                guard let self, self.daemon === proc else { return }
                self.cancelPairing()
                self.running = false
                self.listening = false
                self.daemon = nil
                self.daemonPipe = nil
                if proc.terminationReason == .uncaughtSignal || proc.terminationStatus == 0 {
                    self.status = "接收端已停止。"
                }
            }
        }
        do {
            try child.run()
            daemon = child
            daemonPipe = pipe
            running = true
            UserDefaults.standard.set(address, forKey: "autoMacIP")
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            status = error.localizedDescription
        }
    }

    private func writeJSON(_ data: [String: Any], name: String) throws {
        guard let directory else { return }
        let url = directory.appending(path: name)
        try JSONSerialization.data(withJSONObject: data).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: url.path)
    }
    func openPairing() {
        guard listening else { start(pair: true); return }
        cancelPairing()
        previousPeerWrite = peerWriteDate()
        windowID = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        expires = floor(Date().timeIntervalSince1970 + 60)
        do {
            try writeJSON(["window": windowID, "expires": Int(expires)], name: "open.json")
            status = "在 Windows 点「搜索 Mac」，然后核对两端的号码。"
            refreshPairing()
        } catch { cancelPairing(); status = "无法开启配对：\(error.localizedDescription)" }
    }

    func approve() {
        guard let p = pending, p.window == windowID,
              p.expires > Date().timeIntervalSince1970, approvedID != p.id else { return }
        do {
            try writeJSON(["window": p.window, "id": p.id], name: "approve.json")
            approvedID = p.id
            status = "Mac 已确认，等待 Windows 完成。"
        } catch { status = "无法确认：\(error.localizedDescription)" }
    }

    func cancelPairing() {
        if let directory {
            for name in ["open.json", "approve.json", "pending.json"] {
                try? FileManager.default.removeItem(at: directory.appending(path: name))
            }
        }
        pending = nil
        approvedID = nil
        pairedThisWindow = false
        windowID = ""
        expires = 0
        secondsLeft = 0
    }
    func stop() {
        cancelPairing()
        daemon?.terminate()
    }

    func unlink() {
        cancelPairing()
        if let directory { try? FileManager.default.removeItem(at: directory.appending(path: "peer.json")) }
        readPeer()
        status = peer == nil ? "已解除 Windows 配对。" : "无法解除配对。"
    }

    private func readPeer() {
        let value = directory.flatMap { try? Data(contentsOf: $0.appending(path: "peer.json")) }
            .flatMap { try? JSONDecoder().decode(PairedPeer.self, from: $0) }?.peer
        if value != peer { peer = value }
    }

    private func peerWriteDate() -> Date? {
        guard let directory else { return nil }
        return try? directory.appending(path: "peer.json")
            .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    func refreshPairing() {
        guard running, let directory else { return }
        readPeer()
        guard !windowID.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        secondsLeft = max(0, Int(ceil(expires - now)))
        if secondsLeft == 0 {
            cancelPairing(); status = peer == nil ? "配对窗口已关闭，可以重新开启。" : "接收端已启动。"; return
        }
        if approvedID != nil && peer != nil && peerWriteDate() != previousPeerWrite {
            pending = nil
            if !pairedThisWindow { status = "Windows 配对成功。请保持接收端运行。" }
            pairedThisWindow = true
            return
        }
        if let bytes = try? Data(contentsOf: directory.appending(path: "pending.json")),
           let p = try? JSONDecoder().decode(PairingOffer.self, from: bytes),
           p.id.count == 32, p.code.count == 6, p.window == windowID, p.expires > now {
            pending = p
        } else {
            pending = nil
        }
    }
    var canApprove: Bool { pending?.id != nil && pending?.id != approvedID }
}

struct PairingView: View {
    @ObservedObject var model: PairingModel
    private let clock = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "display.2").font(.system(size: 27, weight: .medium))
                    .foregroundStyle(Color.accentColor).frame(width: 48, height: 48)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text("LuxLink 联动").font(.title2.bold())
                    Text("配对后可从 Windows 一键切回 Mac。").foregroundStyle(.secondary)
                }
                Spacer()
                Label(model.listening ? "接收中" : "未启动", systemImage: "circle.fill")
                    .font(.caption.weight(.medium)).foregroundStyle(model.listening ? .green : .secondary)
            }
            Divider()
            HStack {
                Text("本机局域网")
                Spacer()
                Picker("本机局域网", selection: $model.macIP) {
                    if model.addresses.isEmpty { Text("未找到局域网地址").tag("") }
                    ForEach(model.addresses, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().disabled(model.running || model.busy)
                Button(action: model.refreshAddresses) { Image(systemName: "arrow.clockwise") }
                    .disabled(model.running || model.busy).accessibilityLabel("刷新地址")
            }
            if let p = model.pending {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Windows 正在请求配对").font(.headline)
                    Text(p.code).font(.system(size: 33, weight: .semibold, design: .monospaced))
                        .tracking(4).foregroundStyle(Color.accentColor)
                    Text("只有 Windows 上显示相同号码时，才在两台电脑上点击确认。不用输入号码。")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("号码一致，确认配对") { model.approve() }
                            .buttonStyle(.borderedProminent).disabled(!model.canApprove)
                        Button("拒绝") { model.cancelPairing() }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            } else {
                HStack {
                    if let peer = model.peer {
                        Label("已配对 Windows · \(peer)", systemImage: "checkmark.circle")
                        Spacer()
                        Button("解除配对") { model.unlinkConfirmation = true }
                    } else if model.secondsLeft > 0 {
                        Label("可发现 · 剩余 \(model.secondsLeft) 秒", systemImage: "dot.radiowaves.left.and.right")
                        Spacer()
                        Button("取消") { model.cancelPairing() }
                    } else {
                        Text("未配对 Windows").foregroundStyle(.secondary)
                    }
                }.frame(minHeight: 42)
            }
            HStack {
                Button(model.peer == nil ? "允许 Windows 配对" : "配对另一台 Windows") { model.openPairing() }
                    .buttonStyle(.borderedProminent).disabled(model.busy || model.macIP.isEmpty || model.secondsLeft > 0)
                if model.running {
                    Button("停止接收端") { model.stop() }
                } else {
                    Button("仅启动接收端") { model.start(pair: false) }.disabled(model.busy || model.macIP.isEmpty)
                }
                if model.busy { ProgressView().controlSize(.small) }
            }
            Text(model.status).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24).frame(minWidth: 550, idealWidth: 590, alignment: .topLeading)
        .onReceive(clock) { _ in model.refreshPairing() }
        .onDisappear { model.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.stop() }
        .alert("解除当前 Windows 配对？", isPresented: $model.unlinkConfirmation) {
            Button("解除配对", role: .destructive) { model.unlink() }
            Button("取消", role: .cancel) {}
        }
    }
}

@main struct PairingApp: App {
    @StateObject private var model = PairingModel()
    var body: some Scene {
        WindowGroup("LuxLink · 联动设置") { PairingView(model: model) }
            .windowResizability(.contentSize)
    }
}
