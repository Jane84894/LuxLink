import AppKit
import CoreGraphics
import Foundation

/// 命令行控制入口（对标 Lunar CLI，可通过 /Applications/LuxLink.app/Contents/MacOS/LuxLink 或 luxlink 命令调用）
enum LuxLinkCLI {
    static let cliCommands: Set<String> = ["--help", "-h", "help", "status", "get", "set", "step", "mode", "preset", "facelight", "settings", "save", "osd"]

    static func shouldRunCLI(arguments: [String]) -> Bool {
        guard arguments.count > 1 else { return false }
        let first = arguments[1]
        if first.hasPrefix("-psn_") || first.hasPrefix("-NSDocumentRevisionsDebugMode") {
            return false
        }
        return cliCommands.contains(first.lowercased()) || first.hasPrefix("-")
    }

    static func run(arguments: [String]) -> Int32 {
        let cmd = arguments[1].lowercased()
        switch cmd {
        case "--help", "-h", "help":
            printHelp()
            return 0
        case "--restore-desktop":
            guard arguments.count == 3,
                  let data = Data(base64Encoded: arguments[2]),
                  let identities = try? JSONDecoder().decode([DisplayTopologyService.RecoveryIdentity].self, from: data),
                  let ids = DisplayTopologyService.resolveRecoveryIDs(identities) else { return 2 }
            let active = Set(DisplayTopologyService.activeDisplayIDs())
            let missing = ids.filter { !active.contains($0) }
            guard !missing.isEmpty else { return 0 }
            return MainActor.assumeIsolated {
                DisplayTopologyService.setDesktopEnabled(true, displayIDs: missing) ? 0 : 3
            }
        case "status", "get":
            return runStatus()
        case "set":
            return runSet(args: Array(arguments.dropFirst(2)))
        case "step":
            guard arguments.count >= 3, ["down", "up"].contains(arguments[2].lowercased()) else {
                fputs(L10n.text("用法: luxlink step <down|up>\n"), stderr)
                return 1
            }
            return dispatchOrRunSet(action: "step", value: arguments[2].lowercased())
        case "mode":
            guard arguments.count >= 3 else {
                fputs(L10n.text("用法: luxlink mode <synced|clock|manual>\n"), stderr)
                return 1
            }
            return dispatchOrRunSet(action: "mode", value: arguments[2])
        case "preset":
            guard arguments.count >= 3 else {
                fputs(L10n.text("用法: luxlink preset <预设名称>\n"), stderr)
                return 1
            }
            return dispatchOrRunSet(action: "preset", value: arguments[2])
        case "facelight":
            return dispatchOrRunSet(action: "facelight", value: "toggle")
        case "settings":
            return dispatchOrRunSet(action: "settings", value: "open")
        case "save":
            return dispatchOrRunSet(action: "save", value: "now")
        case "osd":
            let val = arguments.count >= 3 ? arguments[2].lowercased() : "toggle"
            return dispatchOrRunSet(action: "osd", value: val)
        default:
            printHelp()
            return 1
        }
    }

    private static func printHelp() {
        print(L10n.text("cli.help"))
    }

    private final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    private static func runStatus() -> Int32 {
        let monitor = BrightnessMonitor()
        let ddc = DDCController()
        let builtIn = monitor.readBuiltInBrightness()

        let sem = DispatchSemaphore(value: 0)
        let infoBox = Box<ExternalDisplayInfo?>(nil)
        ddc.reconnectAndInspect { discovered in
            infoBox.value = discovered
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 3.0)
        let info = infoBox.value

        if let builtIn {
            print(String(format: "Built-In Brightness : %.0f%% (%.4f)", builtIn * 100, builtIn))
        } else {
            print("Built-In Brightness : Unavailable")
        }

        if let info {
            print("External Display    : \(info.name)")
            print("Transport / DDC     : \(info.isHDMIConverter ? "HDMI Converter" : "DP/USB-C") (0x\(String(format: "%02X", info.chipAddress)))")
            print("Brightness (0x10)   : \(info.initialBrightness.map { "\($0)%" } ?? "N/A")")
            print("Contrast   (0x12)   : \(info.initialContrast.map { "\($0)%" } ?? "Unsupported")")
            print("Volume     (0x62)   : \(info.initialVolume.map { "\($0)%" } ?? "Unsupported")")
            print("Input      (0x60)   : \(InputSourceOption.label(for: info.initialInputSource))")
        } else if let externalName = softwareBrightnessScreenName() {
            print("External Display    : \(externalName)")
            print("Brightness Control  : \(L10n.text("软件调光"))")
        } else {
            print("External Display    : Not connected")
        }
        return 0
    }

    private static func runSet(args: [String]) -> Int32 {
        guard args.count >= 2 else {
            fputs(L10n.text("用法: luxlink set <brightness|contrast|volume|input|subzero|night> <值>\n"), stderr)
            return 1
        }
        let target = args[0].lowercased()
        let val = args[1]
        return dispatchOrRunSet(action: target, value: val)
    }

    private static func dispatchOrRunSet(action: String, value: String) -> Int32 {
        let runningGUI = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.local.LuxLink").isEmpty
        if runningGUI {
            DistributedNotificationCenter.default().postNotificationName(
                SyncEngine.cliNotificationName,
                object: nil,
                userInfo: ["action": action, "value": value],
                deliverImmediately: true
            )
            // 留出极短时间确保分布式通知投递完成
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            print(L10n.interpolate("已发送指令至运行中的 LuxLink：{0} = {1}", action, value))
            return 0
        }

        // 无 GUI 运行时，直接通过 DDCController 执行硬件级指令
        let requiresSoftwareDimming = action == "brightness" && UserDefaults.standard.bool(forKey: SyncEngine.forceSoftwareDimmingKey)
        guard ["brightness", "contrast", "volume", "input"].contains(action), !requiresSoftwareDimming else {
            fputs(L10n.interpolate("提示：'{0}' 需要 LuxLink 菜单栏主程序在运行（请先执行 open /Applications/LuxLink.app）。\n", action), stderr)
            return 1
        }

        let ddc = DDCController()
        let sem = DispatchSemaphore(value: 0)
        let discoveredBox = Box<ExternalDisplayInfo?>(nil)
        ddc.reconnectAndInspect { info in
            discoveredBox.value = info
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 3.0)
        guard discoveredBox.value != nil else {
            if action == "brightness", softwareBrightnessScreenName() != nil {
                fputs(L10n.interpolate("提示：'{0}' 需要 LuxLink 菜单栏主程序在运行（请先执行 open /Applications/LuxLink.app）。\n", action), stderr)
            } else {
                fputs(L10n.text("错误：未检测到支持 DDC/CI 的外接显示器。\n"), stderr)
            }
            return 1
        }

        let writeSem = DispatchSemaphore(value: 0)
        let writeOkBox = Box(false)
        switch action {
        case "brightness":
            guard let n = Int(value) else { fputs(L10n.text("无效亮度值\n"), stderr); return 1 }
            ddc.setBrightness(n) { ok, _ in writeOkBox.value = ok; writeSem.signal() }
        case "contrast":
            guard let n = Int(value) else { fputs(L10n.text("无效对比度值\n"), stderr); return 1 }
            ddc.setContrast(n) { ok, _ in writeOkBox.value = ok; writeSem.signal() }
        case "volume":
            guard let n = Int(value) else { fputs(L10n.text("无效音量值\n"), stderr); return 1 }
            ddc.setVolume(n) { ok, _ in writeOkBox.value = ok; writeSem.signal() }
        case "input":
            guard let opt = InputSourceOption.parseCLI(value) else {
                fputs(L10n.text("无效输入源，可选：hdmi1, hdmi2, dp1, dp2, usbc\n"), stderr)
                return 1
            }
            ddc.setInputSource(Int(opt.rawValue)) { ok, _ in writeOkBox.value = ok; writeSem.signal() }
        default:
            return 1
        }

        _ = writeSem.wait(timeout: .now() + 2.0)
        usleep(50_000)
        if writeOkBox.value {
            print(L10n.interpolate("DDC 写入成功：{0} = {1}", action, value))
            return 0
        } else {
            fputs(L10n.text("DDC 写入失败\n"), stderr)
            return 1
        }
    }

    private static func softwareBrightnessScreenName() -> String? {
        MainActor.assumeIsolated {
            NSScreen.screens.first { screen in
                guard let id = screen.displayID else { return false }
                return CGDisplayIsBuiltin(id) == 0 && CGDisplayIsInMirrorSet(id) == 0
            }?.localizedName
        }
    }
}
