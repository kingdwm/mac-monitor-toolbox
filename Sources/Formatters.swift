import Foundation

enum Fmt {
    /// 菜单栏用的紧凑功率：104W / 4.83W / 0.17W
    static func wattsShort(_ mw: Int) -> String {
        let w = Double(mw) / 1000
        if w >= 100 { return String(format: "%.0fW", w) }
        if w >= 10 { return String(format: "%.1fW", w) }
        return String(format: "%.2fW", w)
    }

    /// 面板/悬浮窗用的功率：104.4 W
    static func watts(_ mw: Int) -> String {
        let w = Double(mw) / 1000
        if w >= 100 { return String(format: "%.0f W", w) }
        if w >= 10 { return String(format: "%.1f W", w) }
        return String(format: "%.2f W", w)
    }

    /// 菜单栏用的紧凑频率：4.38GHz / 338MHz
    static func freqShort(_ mhz: Int) -> String {
        mhz >= 1000 ? String(format: "%.2fGHz", Double(mhz) / 1000) : "\(mhz)MHz"
    }

    /// 面板/悬浮窗用的频率：4.38 GHz
    static func freq(_ mhz: Int) -> String {
        mhz >= 1000 ? String(format: "%.2f GHz", Double(mhz) / 1000) : "\(mhz) MHz"
    }

    /// 菜单栏用的紧凑温度：38°
    static func tempShort(_ celsius: Double) -> String {
        "\(Int(celsius.rounded()))°"
    }

    /// 面板/悬浮窗用的温度：38.4 °C
    static func temp(_ celsius: Double) -> String {
        String(format: "%.1f °C", celsius)
    }

    /// 温度高低的档位：正常 / 偏热 / 过热，用来给文字换颜色
    static func heat(_ celsius: Double) -> Heat {
        if celsius >= 90 { return .critical }
        if celsius >= 70 { return .warm }
        return .normal
    }

    enum Heat {
        case normal, warm, critical
    }

    /// 时长：90 秒 / 5 分钟 / 1 小时 5 分钟
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) 秒" }
        let minutes = total / 60
        let hours = minutes / 60
        if hours > 0 { return "\(hours) 小时" + (minutes % 60 > 0 ? " \(minutes % 60) 分钟" : "") }
        return "\(minutes) 分钟"
    }

    /// 计时：0:42 / 12:05
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// 字节数，十进制单位（与活动监视器一致）：33.2 GB
    static func bytes(_ n: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(n)
        var unit = 0
        while value >= 1000 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return unit == 0 ? "\(n) B" : String(format: "%.1f %@", value, units[unit])
    }

    /// 菜单栏用的紧凑字节数：33.2G
    static func bytesShort(_ n: UInt64) -> String {
        let units = ["B", "K", "M", "G", "T"]
        var value = Double(n)
        var unit = 0
        while value >= 1000 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return unit == 0 ? "\(n)B" : String(format: "%.1f%@", value, units[unit])
    }

    /// 速率：1.2 MB/s
    static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond >= 1 else { return "0 B/s" }
        return bytes(UInt64(bytesPerSecond)) + "/s"
    }

    /// 菜单栏用的紧凑速率：1.2M
    static func rateShort(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond >= 1 else { return "0" }
        return bytesShort(UInt64(bytesPerSecond))
    }
}
