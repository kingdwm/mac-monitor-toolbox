import Foundation
import IOKit

/// Mac 笔记本的电池与充电功率读数。台式机没有电池，读到的结果始终为 nil。
struct BatteryInfo: Equatable {
    /// 是否接通外部电源（充电器 / 显示器反向供电）
    let isExternalConnected: Bool
    /// 是否正在给电池充电
    let isCharging: Bool
    /// 电池是否已充满
    let isFullyCharged: Bool
    /// 当前电量百分比（0…100）
    let percentage: Int

    /// 充电器/电源实时输入功率（W），来自 SMC PDTR（1 Hz 实时）或 AppleSmartBattery PowerTelemetryData.SystemPowerIn；
    /// 未接通外接电源时为 0
    let inputPower: Double?
    /// 充电器实时输入电压（V）
    let inputVoltage: Double?
    /// 充电器实时输入电流（A）
    let inputCurrent: Double?

    /// 电池净充放电功率（W）：正数为充入电池，负数为电池放电，0 为不充不放（已充满或电源直供）
    let batteryPower: Double?
    /// 电池端电压（V）
    let batteryVoltage: Double?
    /// 电池端电流（A）：正数充电、负数放电
    let batteryCurrent: Double?
    /// 电池温度（°C）
    let batteryTemp: Double?
    /// IORegistry PowerTelemetryData 报的整机负载（W），老款无 SMC PSTR 的 MacBook 可作参考
    let telemetrySystemLoad: Double?

    /// 电源适配器协商的最大功率（W），例如 70 W
    let adapterWatts: Int?
    /// 电源适配器协商的电压（V）和电流（A）
    let adapterVoltage: Double?
    let adapterCurrent: Double?
    /// 适配器描述（如 "pd charger"）
    let adapterDescription: String?

    /// 预计充满（充电时）或预计剩余可用（放电时）分钟数；系统还在估算或已充满时为 nil
    let timeRemainingMinutes: Int?
    /// 电池循环次数
    let cycleCount: Int?
    /// 电池健康度百分比（当前满充容量 / 设计容量 × 100）
    let healthPercent: Double?

    /// 状态简述
    var stateText: String {
        if isCharging { return "充电中" }
        if isExternalConnected { return isFullyCharged ? "已充满 · 电源供电" : "外接电源 · 未充电" }
        return "电池供电"
    }

    /// 菜单栏用的短标签：插电充电时显示"充电"，插电未充（已充满/电源直供）显示"电源"，离电显示"电池"
    var menuBarLabel: String {
        if isCharging { return "充电" }
        return isExternalConnected ? "电源" : "电池"
    }

    /// 菜单栏展示的核心功率（W）：
    /// - 接通外接电源时显示充电器实时输入功率（与 USB-C 功率计一致）；
    /// - 离电使用时显示电池实时放电功率（负数，如 -12.4W）
    var menuBarPower: Double? {
        if isExternalConnected {
            return inputPower ?? batteryPower
        }
        return batteryPower
    }
}

/// 通过 IOKit AppleSmartBattery 与 AppleSMC 实时读取 Mac 笔记本的充电功率与电池状态。不需要 root。
/// 优先用 SMC（PDTR / VD0R / ID0R）拿每秒刷新的实时输入功率，因为 IORegistry 的 PowerTelemetryData 每 15–60 秒才更新一次；
/// SMC 读不到时自动退回 AppleSmartBattery 的 PowerTelemetryData / Voltage × InstantAmperage。
/// 只能始终在同一条串行队列上调用。
final class BatteryReader {
    private static let keyPDTR = SMCReader.code("PDTR")
    private static let keyVD0R = SMCReader.code("VD0R")
    private static let keyID0R = SMCReader.code("ID0R")
    private static let keyB0AV = SMCReader.code("B0AV")
    private static let keyB0AC = SMCReader.code("B0AC")
    private static let batteryTempKeys = ["TB0T", "TB1T", "TB2T"].map(SMCReader.code)

    private var service: io_service_t = 0
    /// 校验过的 SMC B0AV / B0AC（电压与 IORegistry 一致才信任其字节序），避免不同代芯片字节序不同导致误读
    private var smcBatteryVerified: Bool?
    /// 记录是否检测到过 SMC DC-In 传感器（PDTR / VD0R / ID0R）
    private var hasSMCDcIn: Bool?

    /// 当前机器是否装有内置电池（台式机启动时即返回 false，后续零开销）
    let hasBattery: Bool

    init() {
        let matching = IOServiceMatching("AppleSmartBattery")
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        if svc != 0 {
            // 确认确实安装了电池（极少数台式机或虚拟环境可能存在空节点）
            var installed = true
            if let prop = IORegistryEntryCreateCFProperty(svc, "BatteryInstalled" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                installed = (prop as? Bool) ?? ((prop as? NSNumber)?.boolValue ?? true)
            }
            if installed {
                self.service = svc
                self.hasBattery = true
            } else {
                IOObjectRelease(svc)
                self.hasBattery = false
            }
        } else {
            self.hasBattery = false
        }
    }

    deinit {
        if service != 0 { IOObjectRelease(service) }
    }

    /// 休眠唤醒后重新绑定 AppleSmartBattery 服务节点
    func reconnect() {
        guard hasBattery else { return }
        if service != 0 {
            IOObjectRelease(service)
            service = 0
        }
        service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        smcBatteryVerified = nil
        // SMC 上有没有充电功率的键也重新探一次：头一回探的时候要是 SMC 正连不上，会被记成"没有"
        hasSMCDcIn = nil
    }

    /// 读一次电池和充电功率；复用已打开的 SMC 连接以获取 1 Hz 实时直流输入功率。
    func read(smc: SMCReader?) -> BatteryInfo? {
        guard hasBattery else { return nil }
        if service == 0 {
            service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            guard service != 0 else { return nil }
        }

        var propertiesRef: Unmanaged<CFMutableDictionary>?
        if IORegistryEntryCreateCFProperties(service, &propertiesRef, kCFAllocatorDefault, 0) != KERN_SUCCESS {
            reconnect()
            guard service != 0,
                  IORegistryEntryCreateCFProperties(service, &propertiesRef, kCFAllocatorDefault, 0) == KERN_SUCCESS else {
                return nil
            }
        }
        guard let props = propertiesRef?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        let external = Self.boolValue(props["ExternalConnected"]) ?? false
        let charging = Self.boolValue(props["IsCharging"]) ?? false
        let fullyCharged = Self.boolValue(props["FullyCharged"]) ?? false
        let currentCap = Self.intValue(props["CurrentCapacity"]) ?? 0
        let maxCap = Self.intValue(props["MaxCapacity"]) ?? 100
        let percentage = maxCap > 0 ? min(100, max(0, Int((Double(currentCap) / Double(maxCap) * 100).rounded()))) : currentCap

        let telemetry = props["PowerTelemetryData"] as? [String: Any]
        let adapter = props["AdapterDetails"] as? [String: Any]
        let batteryData = props["BatteryData"] as? [String: Any]

        // 1. 充电器实时输入功率 / 电压 / 电流（优先 SMC 1 Hz 实时，回退 IORegistry PowerTelemetryData）
        if hasSMCDcIn == nil, let smc {
            hasSMCDcIn = smc.hasKey("PDTR") || (smc.hasKey("VD0R") && smc.hasKey("ID0R"))
        }

        var inputPower: Double?
        var inputVoltage: Double?
        var inputCurrent: Double?

        if external {
            if hasSMCDcIn == true, let smc {
                let smcV = smc.value(code: Self.keyVD0R, allowZero: true)
                let smcI = smc.value(code: Self.keyID0R, allowZero: true)
                let smcP = smc.value(code: Self.keyPDTR, allowZero: true)
                if let v = smcV, v >= 0, v < 60 { inputVoltage = v }
                if let i = smcI, i >= 0, i < 15 { inputCurrent = i }
                if let p = smcP, p >= 0, p < 400 {
                    inputPower = p
                } else if let v = inputVoltage, let i = inputCurrent {
                    inputPower = v * i
                }
            }
            if inputVoltage == nil, let mv = Self.intValue(telemetry?["SystemVoltageIn"]), mv > 0 {
                inputVoltage = Double(mv) / 1000.0
            }
            if inputCurrent == nil, let ma = Self.intValue(telemetry?["SystemCurrentIn"]), ma >= 0 {
                inputCurrent = Double(ma) / 1000.0
            }
            if inputPower == nil {
                if let mw = Self.intValue(telemetry?["SystemPowerIn"]), mw >= 0 {
                    inputPower = Double(mw) / 1000.0
                } else if let v = inputVoltage, let i = inputCurrent {
                    inputPower = v * i
                }
            }
        } else {
            inputPower = 0
            inputVoltage = nil
            inputCurrent = nil
        }

        // 2. 电池端电压、电流、净充放电功率
        let ioVoltageMV = Self.intValue(props["Voltage"]) ?? Self.intValue(props["AppleRawBatteryVoltage"])
        let ioAmperageMA = Self.signedInt64Value(props["InstantAmperage"]) ?? Self.signedInt64Value(props["Amperage"])
        let ioBattPowerMW = Self.signedInt64Value(telemetry?["BatteryPower"]) ?? Self.signedInt64Value(batteryData?["BatteryPower"])

        var batteryVoltage = ioVoltageMV.map { Double($0) / 1000.0 }
        var batteryCurrent = ioAmperageMA.map { Double($0) / 1000.0 }
        var batteryPower: Double?

        // 若 SMC B0AV（小端 mV）与 IORegistry Voltage 一致，则优先采用 SMC 1 Hz 实时电池电流/电压
        if let smc, let refMV = ioVoltageMV, refMV > 5000, refMV < 30000 {
            if smcBatteryVerified == nil {
                if let smcMV = smc.littleEndianInt16(code: Self.keyB0AV, signed: false, allowZero: false) {
                    smcBatteryVerified = abs(smcMV - refMV) <= 500
                } else {
                    smcBatteryVerified = false
                }
            }
            if smcBatteryVerified == true,
               let smcMV = smc.littleEndianInt16(code: Self.keyB0AV, signed: false, allowZero: false),
               let smcMA = smc.littleEndianInt16(code: Self.keyB0AC, signed: true, allowZero: true),
               smcMV > 5000, smcMV < 30000, abs(smcMA) < 20000 {
                batteryVoltage = Double(smcMV) / 1000.0
                batteryCurrent = Double(smcMA) / 1000.0
                batteryPower = Double(smcMV) * Double(smcMA) / 1_000_000.0
            }
        }

        if batteryPower == nil {
            if let mw = ioBattPowerMW {
                batteryPower = Double(mw) / 1000.0
            } else if let v = batteryVoltage, let i = batteryCurrent {
                batteryPower = v * i
            }
        }

        // 3. 电池温度：优先 SMC TB0T/TB1T/TB2T，其次 AppleSmartBattery Temperature（0.01 °C）
        var batteryTemp: Double?
        if let smc {
            var sum = 0.0
            var count = 0
            for key in Self.batteryTempKeys {
                if let t = smc.value(code: key), t > 0, t < 100 {
                    sum += t
                    count += 1
                }
            }
            if count > 0 { batteryTemp = sum / Double(count) }
        }
        if batteryTemp == nil, let rawTemp = Self.intValue(props["Temperature"]), rawTemp > 0 {
            let celsius = Double(rawTemp) / 100.0
            if celsius > 0 && celsius < 100 { batteryTemp = celsius }
        }

        // 4. 适配器协商规格
        let adapterWatts = external ? Self.intValue(adapter?["Watts"]).flatMap { $0 > 0 ? $0 : nil } : nil
        let adapterVoltage = external ? Self.intValue(adapter?["AdapterVoltage"]).flatMap { $0 > 0 ? Double($0) / 1000.0 : nil } : nil
        let adapterCurrent = external ? Self.intValue(adapter?["Current"]).flatMap { $0 > 0 ? Double($0) / 1000.0 : nil } : nil
        let adapterDescription = external ? (adapter?["Description"] as? String) : nil

        // 5. 剩余时间（分钟）
        let rawMinutes: Int?
        if charging {
            rawMinutes = Self.intValue(props["AvgTimeToFull"]) ?? Self.intValue(props["TimeRemaining"])
        } else if !external {
            rawMinutes = Self.intValue(props["AvgTimeToEmpty"]) ?? Self.intValue(props["TimeRemaining"])
        } else {
            rawMinutes = nil
        }
        let timeRemaining = rawMinutes.flatMap { ($0 > 0 && $0 < 6000) ? $0 : nil }

        // 6. 循环次数与健康度
        let cycleCount = Self.intValue(props["CycleCount"])
        let designCap = Self.intValue(batteryData?["DesignCapacity"]) ?? Self.intValue(props["DesignCapacity"])
        let rawMaxCap = Self.intValue(batteryData?["AppleRawMaxCapacity"]) ?? Self.intValue(batteryData?["FullChargeCapacity"]) ?? Self.intValue(props["AppleRawMaxCapacity"])
        let healthPercent: Double?
        if let design = designCap, let full = rawMaxCap, design > 0, full > 0 {
            healthPercent = min(100.0, Double(full) / Double(design) * 100.0)
        } else {
            healthPercent = nil
        }

        let telemetrySystemLoad: Double? = Self.intValue(telemetry?["SystemLoad"]).flatMap { mw in
            mw > 0 && mw < 400_000 ? Double(mw) / 1000.0 : nil
        }

        // 过滤明显离谱的功率毛刺，避免图表或 UI 跳变
        let safeInputPower = inputPower.flatMap { $0.isFinite && $0 >= 0 && $0 < 400 ? $0 : nil }
        let safeBatteryPower = batteryPower.flatMap { $0.isFinite && abs($0) < 400 ? $0 : nil }

        return BatteryInfo(
            isExternalConnected: external,
            isCharging: charging,
            isFullyCharged: fullyCharged,
            percentage: percentage,
            inputPower: safeInputPower,
            inputVoltage: inputVoltage,
            inputCurrent: inputCurrent,
            batteryPower: safeBatteryPower,
            batteryVoltage: batteryVoltage,
            batteryCurrent: batteryCurrent,
            batteryTemp: batteryTemp,
            telemetrySystemLoad: telemetrySystemLoad,
            adapterWatts: adapterWatts,
            adapterVoltage: adapterVoltage,
            adapterCurrent: adapterCurrent,
            adapterDescription: adapterDescription,
            timeRemainingMinutes: timeRemaining,
            cycleCount: cycleCount,
            healthPercent: healthPercent
        )
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        return nil
    }

    /// IORegistry 中有符号 64 位整数有时以无符号位模式返回，需按 bitPattern 还原符号位
    private static func signedInt64Value(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber else { return nil }
        return Int64(bitPattern: n.uint64Value)
    }
}
