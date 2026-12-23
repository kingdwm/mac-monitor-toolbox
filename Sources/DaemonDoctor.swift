import AppKit
import Foundation

/// 守护进程为什么没数据：一项项查下来，给出一份看得懂的报告。
/// 主窗口的提示条用它显示原因；命令行 `--doctor` 打印的是同一份。
enum DaemonDoctor {
    static let label = "com.damowangking.powerbar.powerd"
    static let scriptPath = "/usr/local/lib/powerbar/powerbar-powerd.sh"
    static let plistPath = "/Library/LaunchDaemons/\(label).plist"

    struct Report {
        /// 一句话的结论
        let summary: String
        /// 给人看的完整报告
        let text: String
        /// 机器和守护进程各项检查的那几行（机器、PowerBar、守护进程、launchd、进程、数据）
        var checks: [String] = []
        /// 错误日志的最后几行
        var errorTail: [String] = []
        /// 最近一次安装日志的最后几行
        var installTail: [String] = []
        /// 菜单栏项的问题（被用户设成了隐藏）；没有问题时为 nil
        var menuBarNote: String? = nil

        /// 提示条里显示的几行要点：各项检查 + 错误日志的最后几行（结论另起一行显示，这里不重复）
        var brief: String {
            (checks + errorTail.suffix(3)).joined(separator: "\n")
        }

        /// 同上，外加最近一次安装日志的最后几行
        var briefWithInstallLog: String {
            (checks + errorTail.suffix(3) + installTail.suffix(4)).joined(separator: "\n")
        }
    }

    /// 会跑几个外部命令，放到后台队列里调用
    static func run() -> Report {
        var lines: [String] = []
        func line(_ text: String) {
            lines.append(text)
        }
        // 提示条里要显示的要点：各项检查的那几行、错误日志和安装日志的最后几行
        var checks: [String] = []
        var errorTail: [String] = []
        var installTail: [String] = []
        func check(_ text: String) {
            line(text)
            checks.append(text)
        }

        // 机器
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let model = command("/usr/sbin/sysctl", ["-n", "hw.model"]).output.trimmed
        let chip = command("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"]).output.trimmed
        let architecture = command("/usr/bin/uname", ["-m"]).output.trimmed
        let appleSilicon = architecture == "arm64"
        check("机器：\(model)，\(chip)，macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)（\(architecture)）")

        // 守护进程的文件
        let scriptInstalled = FileManager.default.fileExists(atPath: scriptPath)
        let plistInstalled = FileManager.default.fileExists(atPath: plistPath)
        let powermetricsExists = FileManager.default.isExecutableFile(atPath: "/usr/bin/powermetrics")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        // 装着的采集脚本和 App 包里带的不是同一份：多半是 App 升级了、守护进程没有重装
        let bundledScript = Bundle.main.url(forResource: "powerbar-powerd", withExtension: "sh", subdirectory: "daemon")?.path
        let scriptIsCurrent = sameFile(scriptPath, bundledScript)
        check("PowerBar：版本 \(version)，从 \(Bundle.main.bundlePath) 运行")
        let scriptState = scriptInstalled ? (scriptIsCurrent ? "已安装" : "已安装，但和 App 自带的不是同一份（旧版本，重装守护进程时会一起换新）") : "没有"
        check("守护进程：采集脚本 \(scriptState)；启动项 \(plistInstalled ? "已安装" : "没有")；powermetrics \(powermetricsExists ? "在" : "找不到")")

        // launchd
        let launchd = command("/bin/launchctl", ["print", "system/\(label)"])
        // 从网上下载的 App 里拷出来的文件带着下载隔离标记，launchd 会拒绝加载它，报的错和"旧服务还没退"一模一样
        //（都是 Bootstrap failed: 5），所以要看文件上有没有这个标记，才分得出是哪一种
        let quarantined = plistInstalled && isQuarantined(plistPath)
        var launchdLine = "没加载（launchctl 里找不到这个服务）"
        if launchd.status == 0 {
            let pid = capture("pid = ([0-9]+)", launchd.output)
            let exitCode = capture("last exit code = (.+)", launchd.output)
            launchdLine = "已加载" + (pid.map { "，进程号 \($0)" } ?? "") + (exitCode.map { "，\($0)" } ?? "")
        } else if plistInstalled {
            launchdLine = "启动项文件在，但 launchd 里没有这个服务"
                + (quarantined ? "（文件带着下载隔离标记，系统因此拒绝加载）" : "")
                + "：\(launchd.output.trimmed)"
        }
        check("launchd：\(launchdLine)")

        // 进程
        let processes = command("/bin/ps", ["-axo", "pid=,user=,command="]).output
            .split(separator: "\n").map(String.init)
            .filter { $0.contains("powerbar-powerd") || $0.contains("/usr/bin/powermetrics") }
        let daemonRunning = processes.contains { $0.contains("powerbar-powerd") }
        let powermetricsRunning = processes.contains { $0.contains("/usr/bin/powermetrics") }
        check("进程：守护进程\(daemonRunning ? "在运行" : "不在运行")，powermetrics\(powermetricsRunning ? "在运行" : "不在运行")")
        for process in processes {
            line("  \(process.trimmed)")
        }

        // 数据文件
        var dataLine = "没有 \(PowerReader.path)"
        if let attributes = try? FileManager.default.attributesOfItem(atPath: PowerReader.path) {
            let modified = (attributes[.modificationDate] as? Date).map { String(format: "%.0f 秒前更新", Date().timeIntervalSince($0)) } ?? "不知道什么时候更新"
            if let reading = PowerReader.read() {
                dataLine = "有，\(modified)，\(reading.isFresh ? "是新的" : "已经过期")；内容：CPU \(reading.sample.cpuMW) mW，GPU \(reading.sample.gpuMW) mW"
            } else {
                dataLine = "有，\(modified)，但读不出内容"
            }
        }
        check("数据：\(dataLine)")

        // 守护进程自己写的运行情况和错误日志
        line("运行情况（daemon.status）：")
        if let status = read("/usr/local/var/powerbar/daemon.status") {
            for entry in status.split(separator: "\n") {
                line("  " + entry.trimmingCharacters(in: .whitespaces))
            }
        } else {
            line("  没有 daemon.status（守护进程从来没跑起来过，或者输出目录不对）")
        }
        line("累计采样数：\(read("/usr/local/var/powerbar/sample.count") ?? "没有（一个采样都没写出过）")")
        errorTail = (read("/usr/local/var/powerbar/powerd.err", tail: 12) ?? "").split(separator: "\n").map(String.init)
        line("错误日志（powerd.err 的最后几行）：")
        if !errorTail.isEmpty {
            for entry in errorTail {
                line("  \(entry)")
            }
        } else {
            line("  （空的）")
        }
        // powermetrics 在这台机器上实际输出了什么：格式和脚本对不上时一眼就能看出来
        if let sample = read("/usr/local/var/powerbar/powermetrics-sample.txt", head: 18) {
            line("powermetrics 的原始输出（最近一个采样的前几行）：")
            for entry in sample.split(separator: "\n") {
                line("  \(entry)")
            }
        }

        // 最近一次安装的经过：卸旧服务、加载、有没有出数据
        line("安装日志（install.log 的最后几行）：")
        installTail = (read("/usr/local/var/powerbar/install.log", tail: 14) ?? "").split(separator: "\n").map(String.init)
        if !installTail.isEmpty {
            for entry in installTail {
                line("  \(entry)")
            }
        } else {
            line("  （没有 install.log：v0.5.3 之前装的，或者从来没装过）")
        }

        // 菜单栏项：屏幕有多宽（带刘海的笔记本上，菜单栏右侧能放图标的地方很小）、正在运行的 PowerBar 收到了哪一档、
        // 有没有被设成隐藏。这几行只进报告，不进提示条的要点
        var menuBarNote: String?
        line("菜单栏项：")
        if let screen = NSScreen.main {
            let insets = screen.safeAreaInsets
            line("  主屏幕宽 \(Int(screen.frame.width)) 点\(insets.left > 0 ? "，带刘海（菜单栏左边可用 \(Int(insets.left)) 点、右边可用 \(Int(insets.right)) 点）" : "")，菜单栏高 \(Int(NSStatusBar.system.thickness)) 点")
        }
        let defaults = UserDefaults.standard
        let level = defaults.integer(forKey: "pb.status.level")
        let width = defaults.integer(forKey: "pb.status.width")
        line("  正在运行的 PowerBar 用的是第 \(level) 档（\(level == 0 ? "完整显示" : "菜单栏放不下，已自动精简")）\(width > 0 ? "，宽约 \(width) 点" : "")")
        if StatusBarController.hiddenByUser {
            menuBarNote = "菜单栏项被设成了隐藏（在 系统设置 → 控制中心 的「菜单栏」里关掉了，或者按住 ⌘ 把它拖出了菜单栏）：到 系统设置 → 控制中心，在「菜单栏」里把 PowerBar 改回在菜单栏显示。"
            line("  \(menuBarNote!)")
        }
        if (defaults.persistentDomain(forName: "NSGlobalDomain")?["_HIHideMenuBar"] as? Bool) == true {
            line("  系统开着\"自动隐藏菜单栏\"：鼠标移到屏幕顶边菜单栏才出来")
        }

        // 笔记本电池与充电功率（无需守护进程，供排查）
        let batteryReader = BatteryReader()
        if batteryReader.hasBattery {
            let smc = SMCReader()
            if let batt = batteryReader.read(smc: smc) {
                let input = batt.inputPower.map { String(format: "%.2f W", $0) } ?? "-"
                let battP = batt.batteryPower.map(Fmt.signedWatts) ?? "-"
                let adapter = batt.adapterWatts.map { "\($0) W" } ?? (batt.isExternalConnected ? "外接电源" : "未插电")
                line("电池与充电：\(batt.percentage)%（\(batt.stateText)），电源输入 \(input)，电池功率 \(battP)，适配器 \(adapter)")
            }
        }

        // 结论
        let summary: String
        if !appleSilicon {
            summary = "这台 Mac 不是 Apple 芯片（\(architecture)），PowerBar 只支持 Apple 芯片的机器。"
        } else if let reading = PowerReader.read(), reading.isFresh {
            summary = "守护进程在正常出数据。"
        } else if !powermetricsExists {
            summary = "系统的 /usr/bin/powermetrics 不在了，这台机器采不了功率。"
        } else if !scriptInstalled || !plistInstalled {
            summary = "守护进程还没装上：点「安装守护进程」，输入管理员密码。装过了还这样，就是安装脚本在那台机器上失败了，看下面的错误信息。"
        } else if launchd.status != 0 {
            summary = quarantined
                ? "启动项文件带着下载隔离标记：PowerBar 是从网上下载的，包里的文件拷出来时带上了它，系统因此拒绝加载。v0.5.3 起的安装脚本会先去掉它——点「重新安装守护进程」再试一次；用的还是旧版本，先把 PowerBar 更新了再来。"
                : "守护进程的文件装上了，但 launchd 里没有这个服务：上一次安装多半是卸掉旧服务以后没能把新的加载上（v0.5.2 及之前的安装脚本等得不够久）。点「重新安装守护进程」再试一次；还不行就看下面的安装日志。"
        } else if !daemonRunning {
            summary = "守护进程加载了，但进程不在运行：它启动后大概立刻退出了。看下面的运行情况和错误日志。"
        } else if !powermetricsRunning {
            summary = "守护进程在跑，但 powermetrics 没在跑：它在这台机器上跑不起来。看错误日志里 powermetrics 报的错。"
        } else if PowerReader.read() == nil {
            summary = "守护进程和 powermetrics 都在跑，但没有写出数据：powermetrics 的输出和这台机器的系统版本对不上。看错误日志和运行情况。"
        } else {
            summary = "数据文件在更新，但 App 没有读到新的数据。把这份诊断信息发出来。"
        }
        line("结论：\(summary)")
        return Report(summary: summary, text: lines.joined(separator: "\n"), checks: checks, errorTail: errorTail, installTail: installTail,
                      menuBarNote: menuBarNote)
    }

    /// 跑一个命令，返回退出码和输出
    private static func command(_ launchPath: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, "跑不起来：\(error)")
        }
        // 先把输出读完再等它退出，免得输出太多把管道塞满、卡住
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    /// 文件上有没有下载隔离标记（从网上下载的 App 里拷出来的文件会带着它）
    private static func isQuarantined(_ path: String) -> Bool {
        command("/usr/bin/xattr", ["-p", "com.apple.quarantine", path]).status == 0
    }

    /// 两个文件的内容是不是完全一样（有一个读不到就算不一样）
    private static func sameFile(_ first: String?, _ second: String?) -> Bool {
        guard let first, let second,
              let a = try? Data(contentsOf: URL(fileURLWithPath: first)),
              let b = try? Data(contentsOf: URL(fileURLWithPath: second)) else { return false }
        return a == b
    }

    /// 从文本里取出第一个符合正则的捕获组
    private static func capture(_ pattern: String, _ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range]).trimmed
    }

    /// 读一个文本文件；head / tail 给了就只取开头或最后几行
    private static func read(_ path: String, head: Int? = nil, tail: Int? = nil) -> String? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if let head { lines = Array(lines.prefix(head)) }
        if let tail { lines = Array(lines.suffix(tail)) }
        return lines.joined(separator: "\n").trimmed
    }
}

private extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
