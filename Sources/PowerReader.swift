import Darwin
import Foundation

/// 一个核心簇的活跃频率和活跃时间占比
struct ClusterFreq: Identifiable, Equatable, Decodable {
    let name: String
    let mhz: Int
    let active: Double
    var id: String { name }
}

/// 一个核心的频率和活跃时间占比
struct CoreFreq: Identifiable, Equatable, Decodable {
    let index: Int
    /// 所属核心簇（P0 / P1 / S / E…）
    let cluster: String
    let mhz: Int
    let active: Double
    var id: Int { index }
}

struct PowerSample: Equatable {
    let cpuMW: Int
    let gpuMW: Int
    let aneMW: Int
    let combinedMW: Int
    let thermal: String
    let clusters: [ClusterFreq]
    let cores: [CoreFreq]
    let gpuMHz: Int
    /// 采样窗口内 GPU 处于活跃状态的时间占比（%）
    let gpuActive: Double

    /// 各核心簇中最高的活跃频率，作为菜单栏的"CPU 频率"
    var cpuMHz: Int { clusters.map(\.mhz).max() ?? 0 }
}

/// 读取 root 守护进程（powerbar-powerd）写出的功率/频率 JSON。
/// Apple 芯片的 CPU/GPU 功率只有 root 的 powermetrics 能读到，所以由守护进程采样、这里只读文件。
enum PowerReader {
    private static let pathOverride = ProcessInfo.processInfo.environment["POWERBAR_POWER_FILE"]
    static var path: String { pathOverride ?? "/usr/local/var/powerbar/power.json" }

    /// 守护进程每秒写一次，超过这个时长没更新就当作失效
    static let maxAge: TimeInterval = 5

    struct Reading {
        let sample: PowerSample
        let age: TimeInterval
        var isFresh: Bool { age <= PowerReader.maxAge }
    }

    private struct WirePayload: Decodable {
        let cpu_mw: Int?
        let gpu_mw: Int?
        let ane_mw: Int?
        let combined_mw: Int?
        let thermal: String?
        let clusters: [ClusterFreq]?
        let cores: [CoreFreq]?
        let gpu_mhz: Int?
        let gpu_active: Double?
    }

    private struct CacheKey: Equatable {
        let path: String
        let inode: UInt64
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    private static let cacheLock = NSLock()
    private static var cachedKey: CacheKey?
    private static var cachedSample: PowerSample?
    private static let decoder = JSONDecoder()

    static func read() -> Reading? {
        let currentPath = path
        var st = stat()
        guard stat(currentPath, &st) == 0 else { return nil }

        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        let age = max(0, Date().timeIntervalSince1970 - mtime)
        let key = CacheKey(path: currentPath, inode: st.st_ino, mtimeSec: st.st_mtimespec.tv_sec, mtimeNsec: st.st_mtimespec.tv_nsec)

        // 文件 inode 和修改时间没变就直接复用上次解析结果，省掉重复读盘和 JSON 解码
        cacheLock.lock()
        if cachedKey == key, let sample = cachedSample {
            cacheLock.unlock()
            return Reading(sample: sample, age: age)
        }
        cacheLock.unlock()

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: currentPath)),
              let payload = try? decoder.decode(WirePayload.self, from: data) else { return nil }

        let sample = PowerSample(
            cpuMW: payload.cpu_mw ?? 0,
            gpuMW: payload.gpu_mw ?? 0,
            aneMW: payload.ane_mw ?? 0,
            combinedMW: payload.combined_mw ?? 0,
            thermal: payload.thermal ?? "unknown",
            clusters: payload.clusters ?? [],
            cores: payload.cores ?? [],
            gpuMHz: payload.gpu_mhz ?? 0,
            gpuActive: payload.gpu_active ?? 0
        )

        cacheLock.lock()
        cachedKey = key
        cachedSample = sample
        cacheLock.unlock()
        return Reading(sample: sample, age: age)
    }
}
