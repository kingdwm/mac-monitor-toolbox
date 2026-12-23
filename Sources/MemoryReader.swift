import Foundation

struct MemoryInfo: Equatable {
    var total: UInt64 = 0
    var free: UInt64 = 0
    var active: UInt64 = 0
    var inactive: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    /// 匿名页：各进程自己申请的内存（活动监视器的"App 内存"）
    var anonymous: UInt64 = 0
    /// 文件缓存页（活动监视器的"缓存文件"）
    var fileBacked: UInt64 = 0
    var pageSize: UInt64 = 16384
    var swapUsed: UInt64 = 0
    var swapTotal: UInt64 = 0
    /// 开机以来累计换出到交换空间的页数，用来发现系统开始换页
    var swapouts: UInt64 = 0
    /// kern.memorystatus_vm_pressure_level：1 正常，2 警告，4 严重
    var pressureLevel: Int = 1

    /// 活动监视器口径的"内存已使用" = App 内存 + 联动内存 + 已压缩
    var appMemory: UInt64 { anonymous }
    var cached: UInt64 { fileBacked }
    var used: UInt64 { anonymous + wired + compressed }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    /// 随时可以回收来用的内存 = 文件缓存 + 空闲
    var available: UInt64 { cached + free }
    var pressureName: String {
        switch pressureLevel {
        case 2: return "警告"
        case 4: return "严重"
        default: return "正常"
        }
    }
}

/// 通过 Mach host_statistics64 读取物理内存分页统计（活动监视器同源）。
enum MemoryReader {
    /// 物理内存总量和页大小在本次开机期间恒定，只查一次
    static let totalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    static let pageSize: UInt64 = {
        var pageSize: Int32 = 16384
        var size = MemoryLayout<Int32>.size
        sysctlbyname("hw.pagesize", &pageSize, &size, nil, 0)
        return UInt64(max(4096, pageSize))
    }()
    private static let hostPort: mach_port_t = mach_host_self()

    static func read() -> MemoryInfo {
        var info = MemoryInfo()
        info.total = totalMemory
        info.pageSize = pageSize

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<natural_t>.size)
        let result: kern_return_t = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { integers in
                host_statistics64(hostPort, HOST_VM_INFO64, integers, &count)
            }
        }
        guard result == KERN_SUCCESS else { return info }

        let page = pageSize
        // 与活动监视器保持完全一致：App 内存 = 匿名页 − 可清除页，缓存文件 = 文件页 + 可清除页
        let purgeable = min(UInt64(stats.internal_page_count), UInt64(stats.purgeable_count))
        info.free = UInt64(stats.free_count) * page
        info.active = UInt64(stats.active_count) * page
        info.inactive = UInt64(stats.inactive_count) * page
        info.wired = UInt64(stats.wire_count) * page
        info.compressed = UInt64(stats.compressor_page_count) * page
        info.anonymous = (UInt64(stats.internal_page_count) - purgeable) * page
        info.fileBacked = (UInt64(stats.external_page_count) + purgeable) * page
        info.swapouts = UInt64(stats.swapouts)

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            info.swapUsed = swap.xsu_used
            info.swapTotal = swap.xsu_total
        }

        var level: Int32 = 0
        var levelSize = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0) == 0 {
            info.pressureLevel = Int(level)
        }
        return info
    }
}
