import Foundation

/// 一个温度传感器。value 是 °C；读不到或数值离谱时为 nil
struct TemperatureSensor: Identifiable, Equatable {
    enum Group: String, CaseIterable, Identifiable {
        /// 一个 CPU 核心一个传感器
        case cpuCore
        /// 对应不到单个核心的 CPU 传感器
        case cpu
        case gpu
        case memory
        case ssd
        /// 认不出归属的（只会在 HID 兜底里出现）
        case other
        var id: String { rawValue }

        var title: String {
            switch self {
            case .cpuCore: return "CPU 核心"
            case .cpu: return "CPU"
            case .gpu: return "GPU"
            case .memory: return "内存"
            case .ssd: return "硬盘"
            case .other: return "其他"
            }
        }
    }

    /// SMC 键名或 HID 传感器名，例如 "Tp00"、"PMU tdie1"
    let key: String
    /// 显示名，例如 "核心 1"、"硬盘"
    let label: String
    let group: Group
    let value: Double?
    var id: String { key }
}

/// 芯片里的温度传感器、风扇转速、整机功率和笔记本充电/电池数据，每秒读一轮。不需要 root。
///
/// 优先走 SMC（AppleSMC 用户客户端）：温度（逐核心 `Tp0…` / `Tp` / `Te`、GPU `Tg…`、内存 `Tm…`、硬盘 `TH…`）、
/// 风扇（`F0Ac`）、整机功率（`PSTR`）与笔记本充电输入功率（`PDTR`/`VD0R`/`ID0R`）。
/// SMC 里没有可用的温度键时退回 HID 传感器（PMU tdie / tdev 等），但不影响风扇、整机功率与电池读取。
final class ChipSensorReader {
    struct Reading {
        var sensors: [TemperatureSensor] = []
        /// 风扇转速，单位 RPM
        var fans: [Int] = []
        /// 整机功率，单位 W；没有 PSTR 传感器的机型为 nil
        var systemPower: Double?
        /// 笔记本电池与充电功率；台式机为 nil
        var battery: BatteryInfo?
    }

    private struct Entry {
        let key: String
        let code: UInt32
        let label: String
        let group: TemperatureSensor.Group
    }

    private static let keyPSTR = SMCReader.code("PSTR")

    /// 启动时要是没连上 SMC，唤醒以后再试一次（见 handleWake）
    private var smc = SMCReader()
    /// 仅在 SMC 没有温度传感器时才延迟初始化，避免无谓的 dlopen / dlsym
    private lazy var hid = HIDSensorReader()
    private let batteryReader = BatteryReader()
    private var entries: [Entry] = []
    /// 精简子集（仅菜单栏常驻、面板与主窗口关闭时使用）：大幅减少 SMC 内核往返
    private var leanEntries: [Entry] = []
    private var fanCodes: [UInt32] = []
    private var hasPSTR = false
    private var discovered = false
    private var consecutiveFailures = 0

    /// 当前机器是否装有电池（启动时即可知晓）
    var hasBattery: Bool { batteryReader.hasBattery }

    /// 休眠唤醒后刷新 SMC 与电池句柄，避免休眠归来传感器卡死或读数为 nil
    func handleWake() {
        if smc == nil {
            smc = SMCReader()
        } else {
            _ = smc?.reconnect()
        }
        batteryReader.reconnect()
        consecutiveFailures = 0
        if entries.isEmpty {
            // 头一回没找到传感器（或者那时连不上 SMC）：趁这次重连再找一遍
            discovered = false
        } else {
            // "有没有整机功率、有几个风扇"重新问一遍：头一回问的时候 SMC 正忙的话，答案会被记成"没有"
            hasPSTR = smc?.hasKey("PSTR") ?? false
            let fanCount = min(Int(smc?.value("FNum") ?? 0), 8)
            if fanCount > 0 || fanCodes.isEmpty {
                fanCodes = (0..<fanCount).map { SMCReader.code("F\($0)Ac") }
            }
        }
    }

    /// 读一轮。full 为 false 时仅读取核心抽样传感器（约 14 个键，省去 65%+ 内核调用），
    /// 面板/主窗口打开或烤机时自动切为 full: true 读取全部逐核心与内存传感器。
    func read(full: Bool = true) -> Reading {
        if !discovered { discover() }
        var reading = Reading()
        if let smc {
            if entries.isEmpty {
                reading.sensors = hid?.read() ?? []
            } else {
                let target = (full || leanEntries.isEmpty) ? entries : leanEntries
                var validCount = 0
                reading.sensors = target.map { entry in
                    let raw = smc.value(code: entry.code)
                    // 过滤异常毛刺（<5°C 或 >125°C）防止错误读数污染曲线或误触烤机过热保护
                    let clean = raw.flatMap { ($0.isFinite && $0 >= 5 && $0 <= 125) ? $0 : nil }
                    if clean != nil { validCount += 1 }
                    return TemperatureSensor(key: entry.key, label: entry.label, group: entry.group, value: clean)
                }
                if validCount == 0 {
                    consecutiveFailures += 1
                    if consecutiveFailures >= 2 {
                        _ = smc.reconnect()
                        consecutiveFailures = 0
                    }
                } else {
                    consecutiveFailures = 0
                }
            }
            // 风扇允许 0 RPM（MacBook Pro 低载停转时为 0）
            reading.fans = fanCodes.compactMap {
                smc.value(code: $0, allowZero: true).flatMap { ($0.isFinite && $0 >= 0 && $0 < 20_000) ? Int($0.rounded()) : nil }
            }
            if hasPSTR {
                reading.systemPower = smc.value(code: Self.keyPSTR).flatMap { ($0.isFinite && $0 > 0 && $0 < 600) ? $0 : nil }
            }
        } else {
            reading.sensors = hid?.read() ?? []
        }
        reading.battery = batteryReader.read(smc: smc)
        return reading
    }

    /// 第一次读取时把所有温度键归类一次（枚举 2000 多个键要几百毫秒，所以放在后台队列首次读取时做）
    private func discover() {
        discovered = true
        guard let smc else { return }
        let keys = smc.allKeys()
        // 能读出 0~120 之间数值的 T 开头的键才算温度传感器；这台机器上不存在的键读出来是 0
        let temps = keys.filter { $0.hasPrefix("T") }.filter { key in
            smc.value(key).map { $0 > 0 && $0 < 120 } == true
        }
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let coreKeys = temps.filter { $0.hasPrefix("Tp0") }.sorted()
        let rest = temps.filter { !$0.hasPrefix("Tp0") }
        var entries: [Entry] = []
        // Tp0 开头的键正好和核心数一样多时，认为是一个核心一个，按传感器的顺序编号。
        // 传感器和核心编号的对应关系苹果没有公开，所以编号从 1 起，不和频率那一栏的核心编号对应
        if coreKeys.count == cores {
            entries += coreKeys.enumerated().map {
                Entry(key: $1, code: SMCReader.code($1), label: "核心 \($0 + 1)", group: .cpuCore)
            }
        } else {
            // 其他芯片的 CPU 核心键与逻辑核心数不一一对应，当成一组
            entries += temps.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Te") }.sorted().map {
                Entry(key: $0, code: SMCReader.code($0), label: $0, group: .cpu)
            }
        }
        // GPU 和内存通常有几十个彼此极接近的传感器，抽样读 16 / 12 个即可大幅减少每秒 SMC 内核调用开销
        entries += sample(rest.filter { $0.hasPrefix("Tg") }.sorted(), atMost: 16).map {
            Entry(key: $0, code: SMCReader.code($0), label: $0, group: .gpu)
        }
        entries += sample(rest.filter { $0.hasPrefix("Tm") }.sorted(), atMost: 12).map {
            Entry(key: $0, code: SMCReader.code($0), label: $0, group: .memory)
        }
        let disks = rest.filter { $0.hasPrefix("TH") }.sorted()
        entries += disks.enumerated().map {
            Entry(key: $1, code: SMCReader.code($1), label: disks.count > 1 ? "硬盘 \($0 + 1)" : "硬盘", group: .ssd)
        }
        self.entries = entries
        // 后台常驻精简集合：CPU 抽 6 个、GPU 抽 4 个、全部硬盘（通常 1–2 个），兼顾菜单栏精度与极致低耗
        var lean: [Entry] = []
        let cpuEntries = entries.filter { $0.group == .cpuCore || $0.group == .cpu }
        let gpuEntries = entries.filter { $0.group == .gpu }
        let ssdEntries = entries.filter { $0.group == .ssd }
        lean += sampleEntries(cpuEntries, atMost: 6)
        lean += sampleEntries(gpuEntries, atMost: 4)
        lean += ssdEntries
        self.leanEntries = lean

        let fanCount = min(Int(smc.value("FNum") ?? 0), 8)
        fanCodes = (0..<fanCount).map { SMCReader.code("F\($0)Ac") }
        hasPSTR = smc.hasKey("PSTR")
    }

    private func sampleEntries(_ list: [Entry], atMost limit: Int) -> [Entry] {
        guard list.count > limit else { return list }
        return (0..<limit).map { list[$0 * list.count / limit] }
    }

    /// 等距抽样，最多留 limit 个
    private func sample(_ keys: [String], atMost limit: Int) -> [String] {
        guard keys.count > limit else { return keys }
        return (0..<limit).map { keys[$0 * keys.count / limit] }
    }
}

/// 通过 HID 事件接口读取 Apple 芯片里的温度传感器（PMU tdie / tdev、NAND 等）。不需要 root。
/// SMC 里读不到温度时才用它。这些是私有接口（IOKit 里有符号、SDK 里没有声明），
/// 所以按名字在运行时查找，找不到就不显示温度而不是崩溃。
final class HIDSensorReader {
    private typealias Client = UnsafeMutableRawPointer
    private typealias Service = UnsafeMutableRawPointer

    private typealias CreateFn = @convention(c) (CFAllocator?) -> Client?
    private typealias SetMatchingFn = @convention(c) (Client, CFDictionary?) -> Int32
    private typealias CopyServicesFn = @convention(c) (Client) -> Unmanaged<CFArray>?
    private typealias CopyEventFn = @convention(c) (Service, Int64, Int32, Int64) -> Service?
    private typealias GetFloatFn = @convention(c) (Service, Int32) -> Double
    private typealias CopyPropertyFn = @convention(c) (Service, CFString?) -> Unmanaged<CFTypeRef>?

    /// HID 事件类型：温度
    private static let temperatureEvent: Int64 = 15
    /// 多久重新枚举一次传感器
    private static let discoveryInterval: TimeInterval = 300

    private let handle: UnsafeMutableRawPointer
    private let create: CreateFn
    private let setMatching: SetMatchingFn
    private let copyServices: CopyServicesFn
    private let copyEvent: CopyEventFn
    private let getFloat: GetFloatFn
    private let copyProperty: CopyPropertyFn

    private var client: AnyObject?
    /// 枚举出来的服务数组要一直持有，里面的服务对象才有效
    private var serviceArray: CFArray?
    private var names: [String] = []
    private var services: [(name: String, service: Service)] = []
    private var lastDiscovery = Date.distantPast
    /// 上一轮是否读到过有效值；一轮全部落空（比如睡眠唤醒后）就重新枚举传感器
    private var hadValidValue = true

    init?() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }
        guard let create = symbol("IOHIDEventSystemClientCreate", CreateFn.self),
              let setMatching = symbol("IOHIDEventSystemClientSetMatching", SetMatchingFn.self),
              let copyServices = symbol("IOHIDEventSystemClientCopyServices", CopyServicesFn.self),
              let copyEvent = symbol("IOHIDServiceClientCopyEvent", CopyEventFn.self),
              let getFloat = symbol("IOHIDEventGetFloatValue", GetFloatFn.self),
              let copyProperty = symbol("IOHIDServiceClientCopyProperty", CopyPropertyFn.self) else {
            dlclose(handle)
            return nil
        }
        self.handle = handle
        self.create = create
        self.setMatching = setMatching
        self.copyServices = copyServices
        self.copyEvent = copyEvent
        self.getFloat = getFloat
        self.copyProperty = copyProperty
    }

    deinit {
        dlclose(handle)
    }

    /// 读一轮：每个传感器名一条（同名的几个物理传感器取平均）。
    func read() -> [TemperatureSensor] {
        if !hadValidValue || Date().timeIntervalSince(lastDiscovery) >= HIDSensorReader.discoveryInterval {
            discover()
        }
        hadValidValue = false

        var sums: [String: (total: Double, count: Int)] = [:]
        for (name, service) in services {
            guard let event = copyEvent(service, HIDSensorReader.temperatureEvent, 0, 0) else { continue }
            let value = getFloat(event, Int32(HIDSensorReader.temperatureEvent) << 16)
            Unmanaged<AnyObject>.fromOpaque(event).release()
            // 偶尔会读到离谱的值（比如 -9199），直接丢弃
            guard value.isFinite, value > 0, value < 150 else { continue }
            sums[name, default: (0, 0)].total += value
            sums[name, default: (0, 0)].count += 1
        }
        hadValidValue = !sums.isEmpty
        return names.map { name in
            TemperatureSensor(key: name, label: name.hasPrefix("PMU ") ? String(name.dropFirst(4)) : name,
                              group: HIDSensorReader.classify(name),
                              value: sums[name].map { $0.total / Double($0.count) })
        }
    }

    private func discover() {
        lastDiscovery = Date()
        services = []
        names = []
        if client == nil {
            guard let pointer = create(kCFAllocatorDefault) else { return }
            // 只要厂商页 0xff00、用法 5 的服务，也就是温度传感器
            let matching: [String: Any] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]
            _ = setMatching(pointer, matching as CFDictionary)
            client = Unmanaged<AnyObject>.fromOpaque(pointer).takeRetainedValue()
        }
        guard let client else { return }
        let handle = unsafeBitCast(client, to: Client.self)
        guard let array = copyServices(handle)?.takeRetainedValue() else { return }
        serviceArray = array
        var seen = Set<String>()
        services = (0..<CFArrayGetCount(array)).compactMap { index in
            let service = unsafeBitCast(CFArrayGetValueAtIndex(array, index), to: Service.self)
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String else { return nil }
            seen.insert(name)
            return (name, service)
        }
        names = seen.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// 按名字判断归属。
    private static func classify(_ name: String) -> TemperatureSensor.Group {
        let lower = name.lowercased()
        if lower.hasPrefix("nand") || lower.contains("ssd") { return .ssd }
        if lower.hasPrefix("gpu") || lower.hasPrefix("pmu tdev7") { return .gpu }
        if lower.hasPrefix("pacc") || lower.hasPrefix("eacc") || lower.hasPrefix("cpu") || lower.hasPrefix("pmu tdie") { return .cpu }
        return .other
    }
}
