import AppKit
import Combine
import Darwin
import Foundation

/// 历史曲线上的一个点（使用单调递增序号作 id，避免系统校时或连续采样导致 ForEach id 重复）
struct HistoryPoint: Identifiable, Equatable {
    let id: UInt64
    let time: Date
    let value: Double
}

/// 统一后台采样驱动菜单栏、快捷面板、悬浮窗与主窗口。
/// 支持睡眠/唤醒防抖重置、自定义刷新间隔、笔记本离电自动省电以及后台精简传感器读取。
final class MonitorModel: ObservableObject {
    // 不用逐字段 @Published，改为每次完整采样后统一发一次 objectWillChange.send()，
    // 避免每秒触发十几次视图失效和两次完整重绘。
    private(set) var power: PowerSample?
    private(set) var powerFresh = false
    private(set) var mem = MemoryReader.read()
    private(set) var netIn: Double = 0
    private(set) var netOut: Double = 0
    private(set) var netInTotal: UInt64 = 0
    private(set) var netOutTotal: UInt64 = 0
    private(set) var interfaces: [InterfaceRate] = []
    /// 功率，单位 W
    private(set) var cpuHistory: [HistoryPoint] = []
    private(set) var gpuHistory: [HistoryPoint] = []
    /// 已用内存，单位字节
    private(set) var memHistory: [HistoryPoint] = []
    /// 收发速率，单位字节/秒
    private(set) var netInHistory: [HistoryPoint] = []
    private(set) var netOutHistory: [HistoryPoint] = []
    /// 温度传感器读数（芯片里的传感器，不需要 root）；读不到或还没读到时为空
    private(set) var sensors: [TemperatureSensor] = []
    /// 风扇转速，单位 RPM
    private(set) var fans: [Int] = []
    /// 整机功率，单位 W；没有 PSTR 传感器时为 nil
    private(set) var systemPower: Double?
    /// 其他功率 = 整机功率 − CPU − GPU − ANE，也就是内存、硬盘、风扇和芯片其余部分的功耗，单位 W；
    /// 整机功率或芯片功率缺一个时为 nil
    private(set) var otherPower: Double?
    /// CPU / GPU 温度，单位 °C
    private(set) var cpuTempHistory: [HistoryPoint] = []
    private(set) var gpuTempHistory: [HistoryPoint] = []
    /// 笔记本电池与充电功率；台式机始终为 nil
    private(set) var battery: BatteryInfo?
    /// 充电器输入功率历史（W）
    private(set) var inputPowerHistory: [HistoryPoint] = []
    /// 电池净充放电功率历史（W，正数充电、负数放电）
    private(set) var batteryPowerHistory: [HistoryPoint] = []
    /// 当前机器是否有内置电池
    let hasBattery: Bool
    /// 当前是否处于笔记本离电省电采样模式
    private(set) var isPowerSavingActive = false

    private(set) var releasing = false
    private(set) var lastRelease: MemoryReclaimer.Report?

    /// 烤机是否在进行；烤过一次后 stressReport 里是上一次的结果
    private(set) var stressRunning = false
    private(set) var stressStartedAt = Date()
    /// 计划烤多久；nil 表示一直跑到手动停止
    private(set) var stressDuration: TimeInterval?
    private(set) var stressReport: StressTest.Report?
    private(set) var stressPeakCpuMW = 0
    private(set) var stressPeakGpuMW = 0
    private(set) var stressPeakCpuTemp: Double?
    private(set) var stressPeakGpuTemp: Double?
    private(set) var stressPeakSystemPower: Double?
    private(set) var stressPeakFanRPM = 0

    private struct SampleBundle {
        let time: Date
        let monoNanos: UInt64
        let power: PowerReader.Reading?
        let mem: MemoryInfo
        let netSnapshot: [InterfaceSample]
        let sensors: ChipSensorReader.Reading
    }

    private var timer: Timer?
    private var currentInterval: TimeInterval = 1.0
    private var isSleeping = false
    private var sleepingSince: Date?
    private var lastSnapshot: [InterfaceSample] = []
    private var totals: [String: (in: UInt64, out: UInt64)] = [:]
    private var lastMonoNanos: UInt64 = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
    private var nextPointID: UInt64 = 1
    /// 保留最近 30 分钟数据，兼容 0.5s 极速采样（上限 3800 点）
    private let historyMaxAge: TimeInterval = 1860
    private let historyMaxCount = 3800
    /// 所有 I/O 与硬件采集都在这条后台串行队列完成，主线程零磁盘/内核阻塞
    private let sampleQueue = DispatchQueue(label: "com.damowangking.powerbar.sampler", qos: .utility)
    private let sensorReader = ChipSensorReader()
    private var samplePending = false
    /// 打开了需要全量传感器（逐核心温度、内存温度）的界面数量（主窗口/面板）
    private var detailConsumers = 0
    /// 上一轮读到的整机功率（SMC 读数比 powermetrics 落盘略超前，按上一秒对齐让 芯片 + 其他 = 整机 成立）
    private var previousSystemPower: Double?
    /// 连续几秒因为两边读数对不上而沿用了上一秒的功率
    private var heldPowerTicks = 0
    /// "其他功率"一秒内的变化超过这么多瓦，就认为某一侧的读数出了偏差，这一秒沿用上一秒的读数
    private static let maxOtherPowerJump = 60.0
    /// 对不上最多沿用几秒；一直对不上就照实显示
    private static let maxHeldPowerTicks = 2

    private let stress = StressTest()
    private var stressHotTicks = 0
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    init() {
        self.hasBattery = sensorReader.hasBattery
        // 监听系统休眠/唤醒：休眠暂停定时采样，唤醒后重置网络基准并重连 SMC/电池，避免唤醒后出现假网速峰值或传感器卡死
        let wsCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(wsCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleSleep()
        })
        workspaceObservers.append(wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleWake()
        })
        observers.append(NotificationCenter.default.addObserver(forName: ThemeStore.refreshPolicyChanged, object: nil, queue: .main) { [weak self] _ in
            self?.rescheduleTimerIfNeeded()
        })
    }

    deinit {
        stop()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    /// 面板或主窗口打开时调用，开启全量逐核心/内存传感器读取并立即刷新一次
    func beginDetailObservation() {
        detailConsumers += 1
        if detailConsumers == 1 {
            tick(forceFullSensors: true)
        }
    }

    /// 面板或主窗口关闭时调用，无人查看详情时切回精简后台采样以降低 CPU 与耗电
    func endDetailObservation() {
        detailConsumers = max(0, detailConsumers - 1)
    }

    /// 当前生效的采样间隔（秒）
    var effectiveRefreshInterval: TimeInterval {
        if stressRunning { return min(1.0, ThemeStore.shared.refreshInterval) }
        let base = ThemeStore.shared.refreshInterval
        if hasBattery, ThemeStore.shared.laptopBatterySaver, battery?.isExternalConnected == false {
            return max(2.0, base)
        }
        return base
    }

    /// 守护进程数据失效时为 nil（界面显示 "—"）
    var cpuMW: Int? { powerFresh ? power?.cpuMW : nil }
    var gpuMW: Int? { powerFresh ? power?.gpuMW : nil }
    /// 芯片合计 = CPU + GPU + ANE。不用 powermetrics 自己报的合计：满载时它偶尔会把那个数报错
    var chipMW: Int? { powerFresh ? power.map { $0.cpuMW + $0.gpuMW + $0.aneMW } : nil }
    var cpuMHz: Int? { powerFresh ? power?.cpuMHz : nil }
    var gpuMHz: Int? { powerFresh ? power?.gpuMHz : nil }
    /// 每个核心的频率；守护进程数据失效时为空
    var cores: [CoreFreq] { powerFresh ? (power?.cores ?? []) : [] }
    /// 每个核心的温度；芯片分不出单个核心时为空
    var coreTemps: [TemperatureSensor] { sensors.filter { $0.group == .cpuCore } }
    /// CPU 温度：各核心的平均；没有逐核心传感器时取 CPU 传感器的平均
    var cpuTemp: Double? { averageTemp(of: .cpuCore) ?? averageTemp(of: .cpu) }
    var cpuMaxTemp: Double? { maxTemp(of: .cpuCore) ?? maxTemp(of: .cpu) }
    var gpuTemp: Double? { averageTemp(of: .gpu) }
    var gpuMaxTemp: Double? { maxTemp(of: .gpu) }
    var memoryTemp: Double? { averageTemp(of: .memory) }
    /// 硬盘温度：有多块时取最高的
    var ssdTemp: Double? { maxTemp(of: .ssd) }
    /// 所有温度传感器里的最高值
    var maxTemp: Double? { sensors.compactMap(\.value).max() }
    /// 最热的那个核心
    var hottestCore: TemperatureSensor? {
        coreTemps
            .compactMap { sensor in sensor.value.map { (sensor: sensor, value: $0) } }
            .max { $0.value < $1.value }?
            .sensor
    }

    func averageTemp(of group: TemperatureSensor.Group) -> Double? {
        var total = 0.0
        var count = 0
        for sensor in sensors where sensor.group == group {
            if let value = sensor.value {
                total += value
                count += 1
            }
        }
        return count > 0 ? total / Double(count) : nil
    }

    func maxTemp(of group: TemperatureSensor.Group) -> Double? {
        var best: Double?
        for sensor in sensors where sensor.group == group {
            if let value = sensor.value {
                best = best.map { max($0, value) } ?? value
            }
        }
        return best
    }

    func start() {
        isSleeping = false
        sleepingSince = nil
        tick(forceFullSensors: true)
        scheduleTimer(interval: effectiveRefreshInterval)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func scheduleTimer(interval: TimeInterval) {
        timer?.invalidate()
        currentInterval = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        // 允许系统适当合并空闲定时器唤醒，笔记本省电更明显；烤机时保持紧凑定时
        timer.tolerance = stressRunning ? 0.02 : interval * 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func rescheduleTimerIfNeeded() {
        guard timer != nil, !isSleeping else { return }
        let target = effectiveRefreshInterval
        let saving = hasBattery && ThemeStore.shared.laptopBatterySaver && battery?.isExternalConnected == false && !stressRunning
        if saving != isPowerSavingActive {
            objectWillChange.send()
            isPowerSavingActive = saving
        }
        if abs(target - currentInterval) > 0.05 {
            scheduleTimer(interval: target)
        }
    }

    /// 系统说要休眠了。定时器不停：真睡着的这段时间它本来就不会触发；
    /// 万一系统最后没真的睡（收不到唤醒通知），30 秒后它还在走，就当已经唤醒，免得采样一直停着、菜单栏再不出数
    private func handleSleep() {
        guard !isSleeping else { return }
        isSleeping = true
        sleepingSince = Date()
    }

    private func handleWake() {
        isSleeping = false
        sleepingSince = nil
        // 清空休眠前的网络快照基准，避免唤醒后第一秒算出虚假速率跳变
        lastSnapshot = []
        lastMonoNanos = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        heldPowerTicks = 0
        sampleQueue.async { [weak self] in
            self?.sensorReader.handleWake()
        }
        scheduleTimer(interval: effectiveRefreshInterval)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.tick(forceFullSensors: true)
        }
    }

    /// 最近 seconds 秒内的点，最多取 maxPoints 个（二分查找起点 + 等距抽样，始终保留最新点）
    func window(_ history: [HistoryPoint], seconds: Int, maxPoints: Int = 240) -> [HistoryPoint] {
        guard !history.isEmpty else { return [] }
        let cutoff = Date().addingTimeInterval(-Double(seconds))
        var low = 0
        var high = history.count
        while low < high {
            let mid = (low + high) >> 1
            if history[mid].time < cutoff {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let count = history.count - low
        guard count > 0 else { return [] }
        let step = max(1, count / maxPoints)
        if step == 1 {
            return Array(history[low...])
        }
        var result: [HistoryPoint] = []
        result.reserveCapacity(count / step + 2)
        var index = low
        let lastIndex = history.count - 1
        while index < lastIndex {
            result.append(history[index])
            index += step
        }
        result.append(history[lastIndex])
        return result
    }

    /// 给曲线图用的点：在 window() 的基础上做单位换算，过滤 NaN/Inf 防 SwiftUI Chart 异常
    func series(_ history: [HistoryPoint], seconds: Int, scale: (Double) -> Double = { $0 }) -> [HistoryPoint] {
        window(history, seconds: seconds).compactMap { point in
            let v = scale(point.value)
            return v.isFinite ? HistoryPoint(id: point.id, time: point.time, value: v) : nil
        }
    }

    /// 调试用：一段历史的点数、时间跨度和相邻两点的最小/最大间隔（用来发现断点）
    func summary(_ history: [HistoryPoint], _ name: String) -> String {
        guard history.count > 1, let first = history.first, let last = history.last else { return "\(name): \(history.count) 点" }
        let gaps = zip(history, history.dropFirst()).map { $1.time.timeIntervalSince($0.time) }
        let unordered = zip(history, history.dropFirst()).contains { $1.time < $0.time }
        return String(format: "%@: %d 点, 跨度 %ds, 间隔 %.2f~%.2fs%@", name, history.count,
                      Int(last.time.timeIntervalSince(first.time)), gaps.min() ?? 0, gaps.max() ?? 0, unordered ? ", 顺序错乱" : "")
    }

    /// "释放内存"：守护进程在跑时先清理文件缓存，再按设置决定是否压缩闲置内存
    func releaseMemory() {
        guard !releasing else { return }
        objectWillChange.send()
        releasing = true
        MemoryReclaimer.release(purge: powerFresh, compact: Settings.releaseCompact) { [weak self] report in
            guard let self else { return }
            self.objectWillChange.send()
            self.releasing = false
            self.lastRelease = report
            self.tick()
        }
    }

    /// 一键烤机：CPU 和 GPU 同时跑满。seconds 为 nil 时一直跑到手动停止。
    func startStress(seconds: TimeInterval?) {
        guard !stressRunning else { return }
        objectWillChange.send()
        stressStartedAt = Date()
        stressDuration = seconds
        stressPeakCpuMW = 0
        stressPeakGpuMW = 0
        stressPeakCpuTemp = nil
        stressPeakGpuTemp = nil
        stressPeakSystemPower = nil
        stressPeakFanRPM = 0
        stressHotTicks = 0
        stressReport = nil
        stressRunning = true
        stress.start()
        rescheduleTimerIfNeeded()
    }

    func stopStress(reason: StressTest.StopReason = .manual) {
        guard stressRunning else { return }
        objectWillChange.send()
        stress.stop()
        stressRunning = false
        stressReport = StressTest.Report(seconds: Date().timeIntervalSince(stressStartedAt), reason: reason,
                                         peakCpuMW: stressPeakCpuMW, peakGpuMW: stressPeakGpuMW,
                                         peakCpuTemp: stressPeakCpuTemp, peakGpuTemp: stressPeakGpuTemp,
                                         peakSystemPower: stressPeakSystemPower, peakFanRPM: stressPeakFanRPM)
        rescheduleTimerIfNeeded()
    }

    /// 已经烤了多久（烤完后是上一次的总时长）
    var stressElapsed: TimeInterval {
        stressRunning ? Date().timeIntervalSince(stressStartedAt) : (stressReport?.seconds ?? 0)
    }

    /// 烤机时记录功率、温度、整机功率和风扇峰值；到点或连续 5 秒超温就自动停
    private func trackStress(now: Date) {
        guard stressRunning else { return }
        stressPeakCpuMW = max(stressPeakCpuMW, cpuMW ?? 0)
        stressPeakGpuMW = max(stressPeakGpuMW, gpuMW ?? 0)
        if let cpu = cpuMaxTemp { stressPeakCpuTemp = max(stressPeakCpuTemp ?? 0, cpu) }
        if let gpu = gpuMaxTemp { stressPeakGpuTemp = max(stressPeakGpuTemp ?? 0, gpu) }
        if let power = systemPower { stressPeakSystemPower = max(stressPeakSystemPower ?? 0, power) }
        if let fan = fans.max() { stressPeakFanRPM = max(stressPeakFanRPM, fan) }

        if let duration = stressDuration, now.timeIntervalSince(stressStartedAt) >= duration {
            stopStressLocked(reason: .timeout)
            return
        }
        // 只看 CPU、GPU 和内存：其他传感器里可能有不是温度的键
        let hottest = max(cpuMaxTemp ?? 0, gpuMaxTemp ?? 0, memoryTemp ?? 0)
        if hottest >= StressTest.temperatureLimit {
            stressHotTicks += 1
            if stressHotTicks >= 5 { stopStressLocked(reason: .overheated) }
        } else {
            stressHotTicks = 0
        }
    }

    private func stopStressLocked(reason: StressTest.StopReason) {
        stress.stop()
        stressRunning = false
        stressReport = StressTest.Report(seconds: Date().timeIntervalSince(stressStartedAt), reason: reason,
                                         peakCpuMW: stressPeakCpuMW, peakGpuMW: stressPeakGpuMW,
                                         peakCpuTemp: stressPeakCpuTemp, peakGpuTemp: stressPeakGpuTemp,
                                         peakSystemPower: stressPeakSystemPower, peakFanRPM: stressPeakFanRPM)
    }

    func tick(forceFullSensors: Bool = false) {
        if isSleeping {
            // 通知说马上要休眠，可 30 秒后定时器还在走：系统并没有真的睡，照常采样
            guard let since = sleepingSince, Date().timeIntervalSince(since) > 30 else { return }
            handleWake()
        }
        guard !samplePending else { return }
        samplePending = true
        // 只有在打开面板/主窗口、烤机、离屏渲染或显式请求时才读取全量传感器，后台纯菜单栏常驻时走精简通道
        let fullSensors = forceFullSensors || detailConsumers > 0 || stressRunning || RenderMode.isActive
        sampleQueue.async { [weak self] in
            guard let self else { return }
            let sensors = self.sensorReader.read(full: fullSensors)
            let powerReading = PowerReader.read()
            let mem = MemoryReader.read()
            let monoNanos = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
            let netSnapshot = NetworkReader.snapshot()
            let bundle = SampleBundle(
                time: Date(),
                monoNanos: monoNanos,
                power: powerReading,
                mem: mem,
                netSnapshot: netSnapshot,
                sensors: sensors
            )
            // 挂到 run loop 的 common 模式上，而不是主队列：右键菜单开着的时候主队列的块不跑，
            // 菜单顶上的实时读数和状态栏要靠这个才能每秒更新
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                self?.applySample(bundle)
            }
        }
    }

    private func applySample(_ bundle: SampleBundle) {
        samplePending = false
        let now = bundle.time
        let elapsed = max(0.001, Double(bundle.monoNanos &- lastMonoNanos) / 1e9)
        lastMonoNanos = bundle.monoNanos

        if ProcessInfo.processInfo.environment["POWERBAR_DEBUG"] != nil {
            let bench = Self.benchmark()
            var qos: qos_class_t = QOS_CLASS_UNSPECIFIED
            _ = pthread_get_qos_class_np(pthread_self(), &qos, nil)
            FileHandle.standardError.write(String(format: "tick %.3f bench %.3f qos %d\n", elapsed, bench, qos.rawValue).data(using: .utf8)!)
        }

        // 所有属性在一次 objectWillChange 通知内原子更新，SwiftUI 与状态栏每轮只重绘一次
        objectWillChange.send()

        // 1. 传感器、风扇与电池/充电功率
        sensors = bundle.sensors.sensors
        fans = bundle.sensors.fans
        battery = bundle.sensors.battery
        if let cpu = cpuTemp { append(value: cpu, at: now, to: &cpuTempHistory) }
        if let gpu = gpuTemp { append(value: gpu, at: now, to: &gpuTempHistory) }
        if let batt = battery {
            if let input = batt.inputPower {
                append(value: input, at: now, to: &inputPowerHistory)
            }
            if let battW = batt.batteryPower {
                append(value: battW, at: now, to: &batteryPowerHistory)
            }
        }

        // 2. 芯片功率与整机/其他功率（整机功率沿用上一轮读数与 powermetrics 对齐；首轮直接用当前值）
        let alignedSystemPower = previousSystemPower ?? bundle.sensors.systemPower
        applyPower(bundle.power, alignedSystemPower: alignedSystemPower)
        if let freshSys = bundle.sensors.systemPower {
            previousSystemPower = freshSys
        }

        if ProcessInfo.processInfo.environment["POWERBAR_DEBUG"] != nil {
            let text = String(format: "power cpu %d gpu %d ane %d comb %d pstr %@ other %@ held %d charge %@\n",
                              cpuMW ?? -1, gpuMW ?? -1, power?.aneMW ?? -1, power?.combinedMW ?? -1,
                              systemPower.map { String(format: "%.2f", $0) } ?? "-",
                              otherPower.map { String(format: "%.2f", $0) } ?? "-", heldPowerTicks,
                              battery?.inputPower.map { String(format: "%.2f", $0) } ?? "-")
            FileHandle.standardError.write(text.data(using: .utf8)!)
        }

        append(value: Double(cpuMW ?? 0) / 1000, at: now, to: &cpuHistory)
        append(value: Double(gpuMW ?? 0) / 1000, at: now, to: &gpuHistory)

        // 3. 内存
        mem = bundle.mem
        append(value: Double(mem.used), at: now, to: &memHistory)

        // 4. 网络
        let snapshot = bundle.netSnapshot
        if !lastSnapshot.isEmpty {
            let result = NetworkReader.diff(from: lastSnapshot, to: snapshot, seconds: elapsed)
            netIn = result.inRate
            netOut = result.outRate
            netInTotal &+= result.inBytes
            netOutTotal &+= result.outBytes
            for item in result.interfaces {
                let previous = totals[item.name] ?? (0, 0)
                totals[item.name] = (previous.in &+ item.totalIn, previous.out &+ item.totalOut)
            }
            interfaces = result.interfaces
                .map { InterfaceRate(name: $0.name, inRate: $0.inRate, outRate: $0.outRate,
                                     totalIn: totals[$0.name]?.in ?? 0, totalOut: totals[$0.name]?.out ?? 0) }
                .filter { $0.totalIn + $0.totalOut > 0 }
                .sorted { lhs, rhs in
                    let lr = lhs.inRate + lhs.outRate
                    let rr = rhs.inRate + rhs.outRate
                    if lr != rr { return lr > rr }
                    let lt = lhs.totalIn + lhs.totalOut
                    let rt = rhs.totalIn + rhs.totalOut
                    if lt != rt { return lt > rt }
                    return lhs.name < rhs.name
                }
        } else {
            // 刚启动或者刚唤醒：没有上一秒的快照可比。这一秒的网速记 0，别把睡着以前的旧读数再记进曲线一次
            netIn = 0
            netOut = 0
            interfaces = []
        }
        append(value: netIn, at: now, to: &netInHistory)
        append(value: netOut, at: now, to: &netOutHistory)
        lastSnapshot = snapshot

        // 5. 烤机峰值和超温保护
        trackStress(now: now)

        // 6. 笔记本插拔电源后自动调整采样率（离电省电 / 插电恢复）
        rescheduleTimerIfNeeded()
    }

    /// 更新芯片功率（powermetrics）、整机功率和"其他功率"。几个数放在同一刻更新，
    /// 屏幕上的 CPU + GPU + ANE + 其他 = 整机 始终成立
    private func applyPower(_ reading: PowerReader.Reading?, alignedSystemPower: Double?) {
        guard let reading else {
            heldPowerTicks = 0
            powerFresh = false
            systemPower = alignedSystemPower
            otherPower = nil
            return
        }
        let chip = Double(reading.sample.cpuMW + reading.sample.gpuMW + reading.sample.aneMW) / 1000
        let other = alignedSystemPower.map { $0 - chip }
        let consistent = !reading.isFresh || (other.map { $0 >= 0 && abs($0 - (otherPower ?? $0)) <= Self.maxOtherPowerJump } ?? true)
        if consistent || heldPowerTicks >= Self.maxHeldPowerTicks {
            heldPowerTicks = 0
            power = reading.sample
            powerFresh = reading.isFresh
            systemPower = alignedSystemPower
            otherPower = reading.isFresh ? other.map { max(0, $0) } : nil
        } else {
            heldPowerTicks += 1
        }
    }

    @inline(never) private static func benchmark() -> Double {
        let start = mach_absolute_time()
        var x = 0.123456789
        var checksum = 0.0
        for i in 0..<200_000 {
            x = (x * 1.0000001 + Double(i & 255)).truncatingRemainder(dividingBy: 0.999_999_837)
            checksum += x
        }
        if checksum == 1 { print("unlikely", checksum) }
        return Double(mach_absolute_time() - start) / 1_000_000
    }

    private func append(value: Double, at time: Date, to history: inout [HistoryPoint]) {
        guard value.isFinite else { return }
        let id = nextPointID
        nextPointID &+= 1
        history.append(HistoryPoint(id: id, time: time, value: value))
        if history.count > historyMaxCount {
            let cutoff = time.addingTimeInterval(-historyMaxAge)
            if let keepFrom = history.firstIndex(where: { $0.time >= cutoff }), keepFrom > 0 {
                history.removeFirst(keepFrom)
            } else {
                history.removeFirst(history.count - 3600)
            }
        }
    }
}
