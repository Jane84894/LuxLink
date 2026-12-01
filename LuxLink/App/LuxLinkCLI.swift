import AppKit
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
        case "status", "get":
            return runStatus()
        case "set":
            return runSet(args: Array(arguments.dropFirst(2)))
        case "step":
            guard arguments.count >= 3, ["down", "up"].contains(arguments[2].lowercased()) else {
                fputs("用法: luxlink step <down|up>\n", stderr)
                return 1
            }
            return dispatchOrRunSet(action: "step", value: arguments[2].lowercased())
        case "mode":
            guard arguments.count >= 3 else {
                fputs("用法: luxlink mode <synced|clock|manual>\n", stderr)
                return 1
            }
            return dispatchOrRunSet(action: "mode", value: arguments[2])
        case "preset":
            guard arguments.count >= 3 else {
                fputs("用法: luxlink preset <预设名称>\n", stderr)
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
        print("""
        LuxLink CLI — 双屏亮度同步与显示器控制工具

        用法:
          luxlink status                        查看内置屏与外接显示器实时状态
          luxlink set brightness <-85..100>     设置外接综合亮度（负值为软件压暗）
          luxlink step <down|up>                步进降亮进入/退出零下软件压暗
          luxlink set contrast <0-100>          设置外接显示器硬件对比度
          luxlink set volume <0-100>            设置外接显示器硬件音量
          luxlink set input <hdmi1|hdmi2|dp1|dp2|usbc>  切换输入源
          luxlink set subzero <0-85>            设置零下软件压暗强度（需菜单栏主程序运行）
          luxlink set night <on|off>            开关夜间护眼 Gamma（需菜单栏主程序运行）
          luxlink set easing <easeInOut|easeOut|linear>  设置过渡缓动曲线
          luxlink set speed <off|fast|balanced|smooth>   设置过渡缓冲速度
          luxlink set curvemode <spline|linear> 切换映射曲线平滑样条或折线
          luxlink osd <on|off>                  开关双屏顶部亮度提示条
          luxlink mode <synced|clock|manual>    切换自适应模式（需菜单栏主程序运行）
          luxlink preset <名称>                 应用已保存预设（需菜单栏主程序运行）
          luxlink facelight                     切换视频会议补光灯（需菜单栏主程序运行）
          luxlink settings                      打开详细「主设置」窗口
          luxlink save                          保存全部配置到本地存储
        """)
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
        } else {
            print("External Display    : Not connected")
        }
        return 0
    }

    private static func runSet(args: [String]) -> Int32 {
        guard args.count >= 2 else {
            fputs("用法: luxlink set <brightness|contrast|volume|input|subzero|night> <值>\n", stderr)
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
            print("已发送指令至运行中的 LuxLink：\(action) = \(value)")
            return 0
        }

        // 无 GUI 运行时，直接通过 DDCController 执行硬件级指令
        guard ["brightness", "contrast", "volume", "input"].contains(action) else {
            fputs("提示：'\(action)' 需要 LuxLink 菜单栏主程序在运行（请先执行 open /Applications/LuxLink.app）。\n", stderr)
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
            fputs("错误：未检测到支持 DDC/CI 的外接显示器。\n", stderr)
            return 1
        }

        let writeSem = DispatchSemaphore(value: 0)
        let writeOkBox = Box(false)
        switch action {
        case "brightness":
            guard let n = Int(value) else { fputs("无效亮度值\n", stderr); return 1 }
            ddc.setBrightness(n) { ok, _ in writeOkBox.value = ok; writeSem.signal() }
        case "contrast":
            guard let n = Int(value) else { fputs("无效对比度值\n", stderr); return 1 }
            ddc.setContrast(n) { ok, _ in writeOkBox.value = ok; writeSem.signal() }
        case "volume":
            guard let n = Int(value) else { fputs("无效音量值\n", stderr); return 1 }
            ddc.setVolume(n) { ok, _ in writeOkBox.value = ok; writeSem.signal() }
        case "input":
            guard let opt = InputSourceOption.parseCLI(value) else {
                fputs("无效输入源，可选：hdmi1, hdmi2, dp1, dp2, usbc\n", stderr)
                return 1
            }
            ddc.setInputSource(Int(opt.rawValue)) { ok, _ in writeOkBox.value = ok; writeSem.signal() }
        default:
            return 1
        }

        _ = writeSem.wait(timeout: .now() + 2.0)
        usleep(50_000)
        if writeOkBox.value {
            print("DDC 写入成功：\(action) = \(value)")
            return 0
        } else {
            fputs("DDC 写入失败\n", stderr)
            return 1
        }
    }
}
