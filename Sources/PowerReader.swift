import Foundation

/// 一个核心簇的活跃频率和活跃时间占比
struct ClusterFreq: Identifiable, Equatable {
    let name: String
    let mhz: Int
    let active: Double
    var id: String { name }
}

/// 一个核心的频率和活跃时间占比
struct CoreFreq: Identifiable, Equatable {
    let index: Int
    /// 所属核心簇（P0 / P1 / S…）
    let cluster: String
    let mhz: Int
    let active: Double
    var id: Int { index }
}

struct PowerSample {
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
    static var path: String {
        ProcessInfo.processInfo.environment["POWERBAR_POWER_FILE"] ?? "/usr/local/var/powerbar/power.json"
    }

    /// 守护进程每秒写一次，超过这个时长没更新就当作失效
    static let maxAge: TimeInterval = 5

    struct Reading {
        let sample: PowerSample
        let age: TimeInterval
        var isFresh: Bool { age <= PowerReader.maxAge }
    }

    static func read() -> Reading? {
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }

        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let age = modified.map { Date().timeIntervalSince($0) } ?? .infinity

        let clusters = (object["clusters"] as? [[String: Any]] ?? []).map { entry in
            ClusterFreq(
                name: entry["name"] as? String ?? "?",
                mhz: entry["mhz"] as? Int ?? 0,
                active: entry["active"] as? Double ?? 0
            )
        }
        let cores = (object["cores"] as? [[String: Any]] ?? []).map { entry in
            CoreFreq(
                index: entry["index"] as? Int ?? 0,
                cluster: entry["cluster"] as? String ?? "?",
                mhz: entry["mhz"] as? Int ?? 0,
                active: entry["active"] as? Double ?? 0
            )
        }
        let sample = PowerSample(
            cpuMW: object["cpu_mw"] as? Int ?? 0,
            gpuMW: object["gpu_mw"] as? Int ?? 0,
            aneMW: object["ane_mw"] as? Int ?? 0,
            combinedMW: object["combined_mw"] as? Int ?? 0,
            thermal: object["thermal"] as? String ?? "unknown",
            clusters: clusters,
            cores: cores,
            gpuMHz: object["gpu_mhz"] as? Int ?? 0,
            gpuActive: object["gpu_active"] as? Double ?? 0
        )
        return Reading(sample: sample, age: age)
    }
}
