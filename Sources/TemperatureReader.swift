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

/// 芯片里的温度传感器、风扇转速和整机功率，每秒读一轮。不需要 root。
///
/// 优先走 SMC（AppleSMC 用户客户端）：这台 M5 Max 上有逐核心的 CPU 温度（`Tp00…Tp0y`，18 个）、
/// GPU（`Tg…`）、内存（`Tm…`）、硬盘（`TH…`）、风扇（`F0Ac`）和整机功率（`PSTR`）。
/// SMC 里没有可用的温度键时退回 HID 传感器（PMU tdie / tdev 等），它分不出单个核心。
final class ChipSensorReader {
    struct Reading {
        var sensors: [TemperatureSensor] = []
        /// 风扇转速，单位 RPM
        var fans: [Int] = []
        /// 整机功率，单位 W；笔记本等机型没有
        var systemPower: Double?
    }

    private struct Entry {
        let key: String
        let label: String
        let group: TemperatureSensor.Group
    }

    private let smc = SMCReader()
    private let hid = HIDSensorReader()
    private var entries: [Entry] = []
    private var fanKeys: [String] = []
    private var discovered = false

    /// 读一轮（约 85 个键，20 毫秒左右）。只能始终在同一条串行队列上调用。
    func read() -> Reading {
        if !discovered { discover() }
        var reading = Reading()
        guard let smc else {
            reading.sensors = hid?.read() ?? []
            return reading
        }
        guard !entries.isEmpty else {
            reading.sensors = hid?.read() ?? []
            return reading
        }
        reading.sensors = entries.map { entry in
            TemperatureSensor(key: entry.key, label: entry.label, group: entry.group, value: smc.value(entry.key))
        }
        reading.fans = fanKeys.compactMap { smc.value($0).map { Int($0.rounded()) } }
        reading.systemPower = smc.value("PSTR")
        return reading
    }

    /// 第一次读取时把所有温度键归类一次（枚举 2000 多个键要半秒，所以不放在启动路径上）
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
            entries += coreKeys.enumerated().map { Entry(key: $1, label: "核心 \($0 + 1)", group: .cpuCore) }
        } else {
            // 其他芯片（M1–M4）的 CPU 核心键分不出单个核心，当成一组
            entries += temps.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Te") }.sorted().map { Entry(key: $0, label: $0, group: .cpu) }
        }
        // GPU 有七十个、内存有四十个传感器，数值都很接近，抽样读就够了
        entries += sample(rest.filter { $0.hasPrefix("Tg") }.sorted(), atMost: 36).map { Entry(key: $0, label: $0, group: .gpu) }
        entries += sample(rest.filter { $0.hasPrefix("Tm") }.sorted(), atMost: 20).map { Entry(key: $0, label: $0, group: .memory) }
        let disks = rest.filter { $0.hasPrefix("TH") }.sorted()
        entries += disks.enumerated().map { Entry(key: $1, label: disks.count > 1 ? "硬盘 \($0 + 1)" : "硬盘", group: .ssd) }
        self.entries = entries
        let fanCount = min(Int(smc.value("FNum") ?? 0), 8)
        fanKeys = (0..<fanCount).map { "F\($0)Ac" }
    }

    /// 等距抽样，最多留 limit 个
    private func sample(_ keys: [String], atMost limit: Int) -> [String] {
        guard keys.count > limit else { return keys }
        return (0..<limit).map { keys[$0 * keys.count / limit] }
    }
}

/// 通过 HID 事件接口读取 Apple 芯片里的温度传感器（PMU tdie / tdev、NAND 等）。不需要 root。
/// SMC 里读不到逐核心温度时才用它。这些是私有接口（IOKit 里有符号、SDK 里没有声明），
/// 所以按名字在运行时查找，找不到就不显示温度而不是崩溃。读一次是约 1 毫秒的内核往返。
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
              let copyProperty = symbol("IOHIDServiceClientCopyProperty", CopyPropertyFn.self) else { return nil }
        self.create = create
        self.setMatching = setMatching
        self.copyServices = copyServices
        self.copyEvent = copyEvent
        self.getFloat = getFloat
        self.copyProperty = copyProperty
    }

    /// 读一轮：每个传感器名一条（同名的几个物理传感器取平均）。阻塞约 80 毫秒。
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

    /// 按名字判断归属。M5 的名字是 PMU tdie1…14（裸片传感器，随 CPU 负载同步变化）/ tdev7（GPU）/ NAND CH0 temp。
    private static func classify(_ name: String) -> TemperatureSensor.Group {
        let lower = name.lowercased()
        if lower.hasPrefix("nand") || lower.contains("ssd") { return .ssd }
        if lower.hasPrefix("gpu") || lower.hasPrefix("pmu tdev7") { return .gpu }
        if lower.hasPrefix("pacc") || lower.hasPrefix("eacc") || lower.hasPrefix("cpu") || lower.hasPrefix("pmu tdie") { return .cpu }
        return .other
    }
}
