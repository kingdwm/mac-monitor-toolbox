import Combine
import Foundation

/// 历史曲线上的一个点
struct HistoryPoint: Identifiable, Equatable {
    let time: Date
    let value: Double
    var id: Date { time }
}

/// 每秒采集一次，驱动菜单栏文字、面板、悬浮窗和主窗口。
final class MonitorModel: ObservableObject {
    @Published private(set) var power: PowerSample?
    @Published private(set) var powerFresh = false
    @Published private(set) var mem = MemoryReader.read()
    @Published private(set) var netIn: Double = 0
    @Published private(set) var netOut: Double = 0
    @Published private(set) var netInTotal: UInt64 = 0
    @Published private(set) var netOutTotal: UInt64 = 0
    @Published private(set) var interfaces: [InterfaceRate] = []
    /// 功率，单位 W
    @Published private(set) var cpuHistory: [HistoryPoint] = []
    @Published private(set) var gpuHistory: [HistoryPoint] = []
    /// 已用内存，单位字节
    @Published private(set) var memHistory: [HistoryPoint] = []
    /// 收发速率，单位字节/秒
    @Published private(set) var netInHistory: [HistoryPoint] = []
    @Published private(set) var netOutHistory: [HistoryPoint] = []
    /// 温度传感器读数（芯片里的传感器，不需要 root）；读不到或还没读到时为空
    @Published private(set) var sensors: [TemperatureSensor] = []
    /// 风扇转速，单位 RPM
    @Published private(set) var fans: [Int] = []
    /// 整机功率，单位 W；只有台式机的 SMC 里才有，没有时为 nil
    @Published private(set) var systemPower: Double?
    /// 其他功率 = 整机功率 − CPU − GPU − ANE，也就是内存、硬盘、风扇和芯片其余部分的功耗，单位 W；
    /// 整机功率或芯片功率缺一个时为 nil
    @Published private(set) var otherPower: Double?
    /// CPU / GPU 温度，单位 °C
    @Published private(set) var cpuTempHistory: [HistoryPoint] = []
    @Published private(set) var gpuTempHistory: [HistoryPoint] = []
    @Published private(set) var releasing = false
    @Published private(set) var lastRelease: MemoryReclaimer.Report?

    private var timer: Timer?
    private var lastSnapshot: [InterfaceSample] = []
    private var totals: [String: (in: UInt64, out: UInt64)] = [:]
    private var lastTick = Date()
    /// 保留 30 分钟，每秒一个点
    private let historyLimit = 1800
    /// 读传感器要 20 毫秒左右，只能放到后台队列；上一轮还没回来就跳过这一秒
    private let sensorQueue = DispatchQueue(label: "com.damowangking.powerbar.sensors", qos: .utility)
    private let sensorReader = ChipSensorReader()
    private var sensorReadPending = false
    /// 传感器线程最近读到的一次整机功率。它是即时值，比 powermetrics 的采样（上一秒的平均值，还要晚一两秒才落盘）
    /// 超前，所以每秒算"其他功率"时用的是上一秒读到的这个值，让几个数指的是同一段时间
    private var latestSystemPower: Double?
    /// 连续几秒因为两边读数对不上而沿用了上一秒的功率
    private var heldPowerTicks = 0
    /// "其他功率"一秒内的变化超过这么多瓦，就认为某一侧的读数出了偏差（比如整机反而比芯片小），这一秒沿用上一秒的读数
    private static let maxOtherPowerJump = 60.0
    /// 对不上最多沿用几秒；一直对不上就照实显示
    private static let maxHeldPowerTicks = 2

    /// 守护进程数据失效时为 nil（界面显示 "—"）
    var cpuMW: Int? { powerFresh ? power?.cpuMW : nil }
    var gpuMW: Int? { powerFresh ? power?.gpuMW : nil }
    /// 芯片合计 = CPU + GPU + ANE。不用 powermetrics 自己报的合计：满载时它偶尔会把那个数报错
    ///（比如 CPU 62 W、GPU 68 W，合计却写成 63 W），自己加才和"其他功率"对得上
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
        let values = sensors.filter { $0.group == group }.compactMap(\.value)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    func maxTemp(of group: TemperatureSensor.Group) -> Double? {
        sensors.filter { $0.group == group }.compactMap(\.value).max()
    }

    func start() {
        tick()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// 最近 seconds 秒内的点，最多取 maxPoints 个（等距抽样）
    func window(_ history: [HistoryPoint], seconds: Int, maxPoints: Int = 240) -> [HistoryPoint] {
        let cutoff = Date().addingTimeInterval(-Double(seconds))
        let recent = history.filter { $0.time >= cutoff }
        let step = max(1, recent.count / maxPoints)
        return step == 1 ? recent : stride(from: 0, to: recent.count, by: step).map { recent[$0] }
    }

    /// 给曲线图用的点：在 window() 的基础上做单位换算
    func series(_ history: [HistoryPoint], seconds: Int, scale: (Double) -> Double = { $0 }) -> [HistoryPoint] {
        window(history, seconds: seconds).map { HistoryPoint(time: $0.time, value: scale($0.value)) }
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
        releasing = true
        MemoryReclaimer.release(purge: powerFresh, compact: Settings.releaseCompact) { [weak self] report in
            guard let self = self else { return }
            self.releasing = false
            self.lastRelease = report
            self.tick()
        }
    }

    /// 烤机是否在进行；烤过一次后 stressReport 里是上一次的结果
    @Published private(set) var stressRunning = false
    @Published private(set) var stressStartedAt = Date()
    /// 计划烤多久；nil 表示一直跑到手动停止
    @Published private(set) var stressDuration: TimeInterval?
    @Published private(set) var stressReport: StressTest.Report?
    @Published private(set) var stressPeakCpuMW = 0
    @Published private(set) var stressPeakGpuMW = 0
    @Published private(set) var stressPeakCpuTemp: Double?
    @Published private(set) var stressPeakGpuTemp: Double?
    @Published private(set) var stressPeakSystemPower: Double?
    @Published private(set) var stressPeakFanRPM = 0
    private let stress = StressTest()
    private var stressHotTicks = 0

    /// 一键烤机：CPU 和 GPU 同时跑满。seconds 为 nil 时一直跑到手动停止。
    func startStress(seconds: TimeInterval?) {
        guard !stressRunning else { return }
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
    }

    func stopStress(reason: StressTest.StopReason = .manual) {
        guard stressRunning else { return }
        stress.stop()
        stressRunning = false
        stressReport = StressTest.Report(seconds: Date().timeIntervalSince(stressStartedAt), reason: reason,
                                         peakCpuMW: stressPeakCpuMW, peakGpuMW: stressPeakGpuMW,
                                         peakCpuTemp: stressPeakCpuTemp, peakGpuTemp: stressPeakGpuTemp,
                                         peakSystemPower: stressPeakSystemPower, peakFanRPM: stressPeakFanRPM)
    }

    /// 已经烤了多久（烤完后是上一次的总时长）
    var stressElapsed: TimeInterval {
        stressRunning ? Date().timeIntervalSince(stressStartedAt) : (stressReport?.seconds ?? 0)
    }

    /// 烤机时记录功率峰值，到点就停
    private func trackStressPower(now: Date) {
        guard stressRunning else { return }
        stressPeakCpuMW = max(stressPeakCpuMW, cpuMW ?? 0)
        stressPeakGpuMW = max(stressPeakGpuMW, gpuMW ?? 0)
        if let duration = stressDuration, now.timeIntervalSince(stressStartedAt) >= duration {
            stopStress(reason: .timeout)
        }
    }

    /// 烤机时记录温度、整机功率和风扇的峰值；连续 5 秒超过温度上限就自动停
    private func trackStressSensors() {
        guard stressRunning else { return }
        if let cpu = cpuMaxTemp { stressPeakCpuTemp = max(stressPeakCpuTemp ?? 0, cpu) }
        if let gpu = gpuMaxTemp { stressPeakGpuTemp = max(stressPeakGpuTemp ?? 0, gpu) }
        if let power = systemPower { stressPeakSystemPower = max(stressPeakSystemPower ?? 0, power) }
        if let fan = fans.max() { stressPeakFanRPM = max(stressPeakFanRPM, fan) }
        // 只看 CPU、GPU 和内存：其他传感器里可能有不是温度的键
        let hottest = max(cpuMaxTemp ?? 0, gpuMaxTemp ?? 0, memoryTemp ?? 0)
        if hottest >= StressTest.temperatureLimit {
            stressHotTicks += 1
            if stressHotTicks >= 5 { stopStress(reason: .overheated) }
        } else {
            stressHotTicks = 0
        }
    }

    func tick() {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTick)
        lastTick = now
        // 调试：POWERBAR_DEBUG 设了就打印每秒采集的实际间隔（被 App Nap 节流时会变大），
        // 外加一段固定计算花的时间（进程被降到低频或小核上跑时这个数会变大，用来区分"活变多了"和"跑得慢了"）
        if ProcessInfo.processInfo.environment["POWERBAR_DEBUG"] != nil {
            let bench = Self.benchmark()
            var qos: qos_class_t = QOS_CLASS_UNSPECIFIED
            _ = pthread_get_qos_class_np(pthread_self(), &qos, nil)
            FileHandle.standardError.write(String(format: "tick %.3f bench %.3f qos %d\n", elapsed, bench, qos.rawValue).data(using: .utf8)!)
        }

        applyPower(PowerReader.read())
        trackStressPower(now: now)
        if ProcessInfo.processInfo.environment["POWERBAR_DEBUG"] != nil {
            // 外加这一秒显示的功率拆分：芯片三块、整机、其他，以及是不是沿用了上一秒
            let text = String(format: "power cpu %d gpu %d ane %d comb %d pstr %@ other %@ held %d\n",
                              cpuMW ?? -1, gpuMW ?? -1, power?.aneMW ?? -1, power?.combinedMW ?? -1,
                              systemPower.map { String(format: "%.2f", $0) } ?? "-",
                              otherPower.map { String(format: "%.2f", $0) } ?? "-", heldPowerTicks)
            FileHandle.standardError.write(text.data(using: .utf8)!)
        }
        append(HistoryPoint(time: now, value: Double(cpuMW ?? 0) / 1000), to: &cpuHistory)
        append(HistoryPoint(time: now, value: Double(gpuMW ?? 0) / 1000), to: &gpuHistory)

        mem = MemoryReader.read()
        append(HistoryPoint(time: now, value: Double(mem.used)), to: &memHistory)

        let snapshot = NetworkReader.snapshot()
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
                .sorted { $0.inRate + $0.outRate > $1.inRate + $1.outRate }
        }
        append(HistoryPoint(time: now, value: netIn), to: &netInHistory)
        append(HistoryPoint(time: now, value: netOut), to: &netOutHistory)
        lastSnapshot = snapshot
        readSensors()
    }

    /// 更新芯片功率（powermetrics）、整机功率和"其他功率"。几个数放在同一刻更新，
    /// 屏幕上的 CPU + GPU + ANE + 其他 = 整机 始终成立
    private func applyPower(_ reading: PowerReader.Reading?) {
        guard let reading = reading else {
            heldPowerTicks = 0
            powerFresh = false
            systemPower = latestSystemPower
            otherPower = nil
            return
        }
        let chip = Double(reading.sample.cpuMW + reading.sample.gpuMW + reading.sample.aneMW) / 1000
        let other = latestSystemPower.map { $0 - chip }
        // 守护进程的数据有效时才要求两边对得上：其他功率不能是负数，也不能一秒跳太多
        let consistent = !reading.isFresh || (other.map { $0 >= 0 && abs($0 - (otherPower ?? $0)) <= Self.maxOtherPowerJump } ?? true)
        if consistent || heldPowerTicks >= Self.maxHeldPowerTicks {
            heldPowerTicks = 0
            power = reading.sample
            powerFresh = reading.isFresh
            systemPower = latestSystemPower
            otherPower = reading.isFresh ? other : nil
        } else {
            heldPowerTicks += 1
        }
    }

    /// 调试：固定的一段计算，返回耗时（毫秒）。结果用进校验和，编译器没法把循环省掉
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

    private func readSensors() {
        guard !sensorReadPending else { return }
        sensorReadPending = true
        sensorQueue.async { [weak self] in
            let reading = self?.sensorReader.read() ?? ChipSensorReader.Reading()
            // 挂到 run loop 的 common 模式上，而不是主队列：右键菜单开着的时候主队列的块不跑，
            // 菜单顶上的实时读数要靠这个才能每秒更新
            RunLoop.main.perform(inModes: [.common]) { self?.applySensors(reading) }
        }
    }

    private func applySensors(_ reading: ChipSensorReader.Reading) {
        sensorReadPending = false
        sensors = reading.sensors
        fans = reading.fans
        // 某一秒没读到整机功率时沿用上一次的，免得界面闪成 "—"
        latestSystemPower = reading.systemPower ?? latestSystemPower
        // 读不到的秒不记点，免得曲线掉到 0
        let now = Date()
        if let cpu = cpuTemp { append(HistoryPoint(time: now, value: cpu), to: &cpuTempHistory) }
        if let gpu = gpuTemp { append(HistoryPoint(time: now, value: gpu), to: &gpuTempHistory) }
        trackStressSensors()
    }

    private func append(_ point: HistoryPoint, to history: inout [HistoryPoint]) {
        history.append(point)
        if history.count > historyLimit {
            history.removeFirst(history.count - historyLimit)
        }
    }
}
