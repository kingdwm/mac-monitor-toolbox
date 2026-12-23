import Foundation

struct InterfaceSample: Equatable {
    let name: String
    let inBytes: UInt64
    let outBytes: UInt64
}

struct InterfaceRate: Identifiable {
    let name: String
    let inRate: Double
    let outRate: Double
    /// 本次运行以来的累计流量
    let totalIn: UInt64
    let totalOut: UInt64
    var id: String { name }
}

/// 通过 getifaddrs 读取各网络接口的收发字节计数。
enum NetworkReader {
    struct Diff {
        var inRate: Double
        var outRate: Double
        var inBytes: UInt64
        var outBytes: UInt64
        var interfaces: [InterfaceRate]
    }

    /// 所有已启用、已连接、非回环接口的累计收发字节数
    static func snapshot() -> [InterfaceSample] {
        var samples: [InterfaceSample] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return samples }
        defer { freeifaddrs(list) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            cursor = current.pointee.ifa_next
            guard let address = current.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK) else { continue }
            let flags = Int32(current.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0 else { continue }
            guard let data = current.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) else { continue }
            samples.append(InterfaceSample(
                name: String(cString: current.pointee.ifa_name),
                inBytes: UInt64(data.pointee.ifi_ibytes),
                outBytes: UInt64(data.pointee.ifi_obytes)
            ))
        }
        return samples
    }

    /// if_data 里的计数器只有 32 位，按回绕处理
    static func delta(_ new: UInt64, _ old: UInt64) -> UInt64 {
        (new &- old) & 0xFFFF_FFFF
    }

    static func diff(from old: [InterfaceSample], to new: [InterfaceSample], seconds: Double) -> Diff {
        let oldByName = Dictionary(old.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let seconds = max(seconds, 0.001)
        var rates: [InterfaceRate] = []
        var inSum: UInt64 = 0
        var outSum: UInt64 = 0
        for sample in new {
            guard let previous = oldByName[sample.name] else { continue }
            let inDelta = delta(sample.inBytes, previous.inBytes)
            let outDelta = delta(sample.outBytes, previous.outBytes)
            inSum &+= inDelta
            outSum &+= outDelta
            rates.append(InterfaceRate(
                name: sample.name,
                inRate: Double(inDelta) / seconds,
                outRate: Double(outDelta) / seconds,
                totalIn: inDelta,
                totalOut: outDelta
            ))
        }
        return Diff(inRate: Double(inSum) / seconds, outRate: Double(outSum) / seconds, inBytes: inSum, outBytes: outSum, interfaces: rates)
    }
}
