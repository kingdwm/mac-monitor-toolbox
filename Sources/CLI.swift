import Foundation

/// 命令行调试模式的输出：`--once` 打印一次读数，`--release` 执行一次内存释放。
enum CLI {
    static func printOnce(seconds: Double) {
        print("mem \(summary(MemoryReader.read()))")

        if let reading = PowerReader.read() {
            let sample = reading.sample
            print("power fresh=\(reading.isFresh) age=\(String(format: "%.1f", reading.age))s cpu=\(sample.cpuMW)mW gpu=\(sample.gpuMW)mW ane=\(sample.aneMW)mW combined=\(sample.combinedMW)mW thermal=\(sample.thermal)")
            let clusters = sample.clusters.map { "\($0.name):\(Fmt.freq($0.mhz))/\(String(format: "%.0f", $0.active))%" }.joined(separator: " ")
            print("freq cpu(max)=\(Fmt.freq(sample.cpuMHz)) gpu=\(Fmt.freq(sample.gpuMHz))/\(String(format: "%.0f", sample.gpuActive))% clusters=[\(clusters)]")
            if !sample.cores.isEmpty {
                let cores = sample.cores.map { "\($0.index):\($0.cluster)/\($0.mhz)MHz/\(String(format: "%.0f", $0.active))%" }.joined(separator: " ")
                print("cores(\(sample.cores.count)) \(cores)")
            }
        } else {
            print("power: 无数据（守护进程未运行？）")
        }

        // 温度、风扇和整机功率走机器内部的传感器，不需要守护进程
        let sensors = ChipSensorReader().read()
        if sensors.sensors.isEmpty {
            print("sensors: 读不到（此机型没有可读的温度传感器？）")
        } else {
            func average(_ group: TemperatureSensor.Group) -> String {
                let values = sensors.sensors.filter { $0.group == group }.compactMap(\.value)
                return values.isEmpty ? "-" : String(format: "%.1f", values.reduce(0, +) / Double(values.count))
            }
            func top(_ group: TemperatureSensor.Group) -> String {
                sensors.sensors.filter { $0.group == group }.compactMap(\.value).max().map { String(format: "%.1f", $0) } ?? "-"
            }
            let cores = sensors.sensors.filter { $0.group == .cpuCore }.compactMap { $0.value.map { String(format: "%.0f", $0) } }
            print("temp cpu=\(average(.cpuCore))/\(average(.cpu)) max=\(top(.cpuCore))/\(top(.cpu)) cores=[\(cores.joined(separator: " "))]")
            print("temp gpu=\(average(.gpu)) max=\(top(.gpu))  memory=\(average(.memory)) max=\(top(.memory))  ssd=\(top(.ssd))  sensors=\(sensors.sensors.count)")
        }
        print("fans \(sensors.fans.map(String.init).joined(separator: " / ")) rpm  systemPower \(sensors.systemPower.map { String(format: "%.2f W", $0) } ?? "-")")
        if let batt = sensors.battery {
            let input = batt.inputPower.map { String(format: "%.2f W", $0) } ?? "-"
            let inputVI: String = {
                if let v = batt.inputVoltage, let i = batt.inputCurrent {
                    return String(format: " (%.2fV * %.3fA)", v, i)
                }
                return ""
            }()
            let battP = batt.batteryPower.map(Fmt.signedWatts) ?? "-"
            let adapter = batt.adapterWatts.map { "\($0)W" } ?? (batt.isExternalConnected ? "外接电源" : "未插电")
            let cycles = batt.cycleCount.map { " cycles=\($0)" } ?? ""
            let health = batt.healthPercent.map { String(format: " health=%.1f%%", $0) } ?? ""
            let temp = batt.batteryTemp.map { String(format: " temp=%.1f°C", $0) } ?? ""
            print("battery \(batt.percentage)% [\(batt.stateText)] input=\(input)\(inputVI) battPower=\(battP) adapter=\(adapter)\(cycles)\(health)\(temp)")
        }

        let before = NetworkReader.snapshot()
        Thread.sleep(forTimeInterval: seconds)
        let after = NetworkReader.snapshot()
        let result = NetworkReader.diff(from: before, to: after, seconds: seconds)
        print(String(format: "net in=%.0f B/s out=%.0f B/s over %.1fs", result.inRate, result.outRate, seconds))
        for item in result.interfaces.sorted(by: { $0.name < $1.name }) {
            print("  \(item.name) ↓\(Fmt.rate(item.inRate)) ↑\(Fmt.rate(item.outRate))")
        }
    }

    /// 守护进程诊断（`--doctor`）：机器、守护进程的文件、launchd、进程、数据、日志一项项查一遍，
    /// 换了一台 Mac 装上以后没有数据时，把这份报告发出来就能看出是哪一步没通
    static func doctor() {
        let report = DaemonDoctor.run()
        print(report.summary)
        print()
        print(report.text)
        print()
        print("把上面这些内容整段拷下来发给开发者，就能看出是哪一步没通。")
        if let note = report.menuBarNote {
            print()
            print("菜单栏：\(note)")
        }
        exit(report.summary.hasPrefix("守护进程在正常出数据") ? 0 : 1)
    }

    /// 问 GitHub 上最新的发布版本，打印有没有新版本（`--check-update`）
    static func checkUpdate() {
        switch Updater.shared.checkNow() {
        case .available(let release):
            print("有新版本 \(release.tag)（当前 \(AppInfo.version)）：\(release.name)")
            print("发布页面：\(release.page.absoluteString)")
            print(release.asset.map { "安装包：\($0.url.absoluteString)（\($0.size) 字节）" } ?? "这个版本没有附带安装包")
        case .upToDate(let tag):
            print("已是最新版本（当前 \(AppInfo.version)，GitHub 上最新的是 \(tag)）")
        case .failed(let failure):
            print("检查更新失败：\(failure.message)")
            exit(1)
        }
        exit(0)
    }

    /// `--install-update [标签]`：走一遍"下载发布包 → 校验 → 替换掉这份 App → 重新打开"。
    /// 默认取最新版本；给了标签号就取那个版本（标签先核对过写法），调试时用它试"往旧版本换"。
    /// 替换的是运行这个命令的那份 App 所在的位置
    static func installUpdate(tag: String?) {
        let destination = Bundle.main.bundleURL
        guard !AppRelocator.isRunningFromDiskImage else {
            print("现在是从安装镜像里运行的，没法原地更新")
            exit(1)
        }
        switch Updater.shared.fetch(tag: tag) {
        case .failure(let error):
            print("取不到发布信息：\(error.message)")
            exit(1)
        case .success(let release):
            guard let asset = release.asset else {
                print("\(release.tag) 没有附带 PowerBar.dmg")
                exit(1)
            }
            print("下载 \(release.tag) 的 \(asset.name)…")
            let (file, error) = Transfer().startSync(asset.url)
            guard let file else {
                print("下载失败：\(error.map { "\($0)" } ?? "未知原因")")
                exit(1)
            }
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                let old = try Updater.replace(withPackage: file, asset: asset, destination: destination)
                print("已把 \(destination.path) 换成 \(release.tag)，旧包挪到了 \(old.path)")
                if Updater.relaunchAfterExit(removing: old, destination: destination) {
                    print("这个命令退出后会打开新的那份，并清掉旧包")
                    exit(0)
                }
                try? FileManager.default.removeItem(at: old)
                print("没能启动负责重新打开的小进程，手动打开一次 PowerBar 即可")
                exit(1)
            } catch {
                print("没装上：\((error as? UpdateError)?.message ?? "\(error)")")
                exit(1)
            }
        }
    }

    /// 列出 SMC 里所有温度键、风扇转速、整机和充电直流输入功率的当前值（查一台机器上有哪些传感器时用）
    static func dumpSMC() {
        guard let smc = SMCReader() else {
            print("打不开 AppleSMC")
            exit(1)
        }
        let powerKeys: Set<String> = ["PSTR", "PDTR", "VD0R", "ID0R"]
        let keys = smc.allKeys().filter { $0.hasPrefix("T") || $0.hasPrefix("F") || powerKeys.contains($0) }
        for key in keys {
            if let value = smc.value(key, allowZero: powerKeys.contains(key)) {
                print("\(key)\t\(String(format: value == value.rounded() ? "%.0f" : "%.3f", value))")
            }
        }
        print("（共 \(keys.count) 个键，上面是能读出值的）")
        exit(0)
    }

    /// 一键烤机的命令行版：跑 seconds 秒，每秒打印功率和各核活跃度，结束时打印峰值
    static func stress(seconds: Double) {
        let stress = StressTest()
        stress.start()
        let start = Date()
        var peakCpu = 0, peakGpu = 0
        print("烤机 \(Int(seconds)) 秒（CPU \(StressTest.cpuThreads) 线程 + GPU）…")
        while Date().timeIntervalSince(start) < seconds {
            Thread.sleep(forTimeInterval: 1)
            guard let reading = PowerReader.read() else { continue }
            peakCpu = max(peakCpu, reading.sample.cpuMW)
            peakGpu = max(peakGpu, reading.sample.gpuMW)
            let active = reading.sample.cores.map { Int($0.active.rounded()) }
            let clusters = reading.sample.clusters.map { "\($0.name):\($0.mhz)MHz" }.joined(separator: " ")
            print(String(format: "%ds  CPU %.1fW  GPU %.1fW  GPU 活跃 %.0f%%  热压力 %@  各核活跃 %d~%d%%  [%@]",
                         Int(Date().timeIntervalSince(start)), Double(reading.sample.cpuMW) / 1000, Double(reading.sample.gpuMW) / 1000,
                         reading.sample.gpuActive, reading.sample.thermal, active.min() ?? 0, active.max() ?? 0, clusters))
        }
        stress.stop()
        print(String(format: "结束：CPU 峰值 %.1fW，GPU 峰值 %.1fW", Double(peakCpu) / 1000, Double(peakGpu) / 1000))
        exit(0)
    }

    /// mode：all（清理文件缓存 + 压缩）、purge（只清理文件缓存）、compact（只压缩）
    static func release(mode: String) {
        let purge = mode != "compact"
        let compact = mode != "purge"
        print("before:     \(summary(MemoryReader.read()))")
        MemoryReclaimer.release(purge: purge, compact: compact) { report in
            print("purged=\(report.afterPurge != nil) compacted=\(report.compaction != nil) seconds=\(String(format: "%.1f", report.seconds))")
            if let compaction = report.compaction {
                print("compaction: allocated=\(Fmt.bytes(compaction.allocated)) maxPressure=\(compaction.maxPressure) reason=\(compaction.reason)")
            }
            if let afterPurge = report.afterPurge {
                print("afterPurge: \(summary(afterPurge))")
            }
            print("after:      \(summary(report.after))")
            exit(0)
        }
        RunLoop.main.run()
    }

    private static func summary(_ mem: MemoryInfo) -> String {
        "used=\(Fmt.bytes(mem.used)) app=\(Fmt.bytes(mem.appMemory)) wired=\(Fmt.bytes(mem.wired)) compressed=\(Fmt.bytes(mem.compressed)) cached=\(Fmt.bytes(mem.cached)) free=\(Fmt.bytes(mem.free)) swapUsed=\(Fmt.bytes(mem.swapUsed)) swapouts=\(mem.swapouts) pressure=\(mem.pressureName)"
    }
}
