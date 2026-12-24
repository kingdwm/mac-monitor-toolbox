import Darwin
import Foundation

struct InterfaceSample: Equatable {
    let name: String
    let inBytes: UInt64
    let outBytes: UInt64
    /// 是否是 64 位计数器（sysctl NET_RT_IFLIST2）；回退到 getifaddrs 时为 32 位
    let is64Bit: Bool
}

struct InterfaceRate: Identifiable, Equatable {
    let name: String
    let inRate: Double
    let outRate: Double
    /// 本次运行以来的累计流量
    let totalIn: UInt64
    let totalOut: UInt64
    var id: String { name }
}

/// 通过 sysctl NET_RT_IFLIST2 读取各网络接口的 64 位收发字节计数（不回绕、接口重置不误判为 4GB 峰值），
/// 并剔除 VPN 隧道/网桥等虚拟镜像接口对总速率的双重计算。
enum NetworkReader {
    struct Diff {
        var inRate: Double
        var outRate: Double
        var inBytes: UInt64
        var outBytes: UInt64
        var interfaces: [InterfaceRate]
    }

    private static let sdlDataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) ?? 8

    /// 这些虚拟隧道/网桥接口的流量会同时经过物理网卡（如 en0），汇总总速率时不重复计入，仍保留在分接口明细中
    private static func isVirtualTunnelOrBridge(_ name: String) -> Bool {
        name.hasPrefix("utun")
            || name.hasPrefix("ipsec")
            || name.hasPrefix("bridge")
            || name.hasPrefix("gif")
            || name.hasPrefix("stf")
            || name.hasPrefix("ppp")
            || name.hasPrefix("feth")
    }

    /// 所有已启用、已连接、非回环接口的累计收发字节数（优先 64 位 sysctl，失败时回退 getifaddrs）
    static func snapshot() -> [InterfaceSample] {
        if let samples = snapshot64() {
            return samples
        }
        return snapshot32()
    }

    private static func snapshot64() -> [InterfaceSample]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        // 留一点余量，防止两次调用之间接口表微增导致 ENOMEM
        var buffer = [UInt8](repeating: 0, count: length + 512)
        var actual = buffer.count
        guard sysctl(&mib, 6, &buffer, &actual, nil, 0) == 0, actual > 0 else { return nil }

        var samples: [InterfaceSample] = []
        samples.reserveCapacity(16)
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= actual {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let msgLen = Int(header.ifm_msglen)
                guard msgLen > 0, offset + msgLen <= actual else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2,
                   offset + MemoryLayout<if_msghdr2>.size <= actual {
                    let msg = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let flags = msg.ifm_flags
                    if (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0, (flags & IFF_LOOPBACK) == 0 {
                        let sdlOffset = offset + MemoryLayout<if_msghdr2>.size
                        if sdlOffset + MemoryLayout<sockaddr_dl>.size <= offset + msgLen {
                            let sdl = raw.loadUnaligned(fromByteOffset: sdlOffset, as: sockaddr_dl.self)
                            let nameLen = Int(sdl.sdl_nlen)
                            let nameStart = sdlOffset + sdlDataOffset
                            if nameLen > 0, nameStart + nameLen <= offset + msgLen,
                               let name = String(bytes: raw[nameStart..<(nameStart + nameLen)], encoding: .utf8) {
                                samples.append(InterfaceSample(
                                    name: name,
                                    inBytes: msg.ifm_data.ifi_ibytes,
                                    outBytes: msg.ifm_data.ifi_obytes,
                                    is64Bit: true
                                ))
                            }
                        }
                    }
                }
                offset += msgLen
            }
        }
        return samples
    }

    private static func snapshot32() -> [InterfaceSample] {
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
                outBytes: UInt64(data.pointee.ifi_obytes),
                is64Bit: false
            ))
        }
        return samples
    }

    /// 64 位计数器不会回绕：new < old 表示网卡重启/重建重置了计数，按新值算增量而非回绕。
    /// 仅回退 32 位路径时做 32 位回绕保护（若跳变超过 2 GB 也视为接口重置）。
    /// 调用的一方保证 new 和 old 来自同一种计数（都是 64 位或都是 32 位），见 diff
    static func delta(_ new: UInt64, _ old: UInt64, is64Bit: Bool = true) -> UInt64 {
        if new >= old { return new - old }
        if is64Bit { return new }
        let wrapped = (new &- old) & 0xFFFF_FFFF
        return wrapped < 0x8000_0000 ? wrapped : new
    }

    static func diff(from old: [InterfaceSample], to new: [InterfaceSample], seconds: Double) -> Diff {
        let oldByName = Dictionary(old.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let seconds = max(seconds, 0.001)
        var rates: [InterfaceRate] = []
        rates.reserveCapacity(new.count)
        var inSum: UInt64 = 0
        var outSum: UInt64 = 0
        var fallbackInSum: UInt64 = 0
        var fallbackOutSum: UInt64 = 0
        var hasPhysicalTraffic = false

        for sample in new {
            guard let previous = oldByName[sample.name] else { continue }
            // 这一下和上一下用的不是同一种计数（64 位的 sysctl 偶尔失败、那一下退回 32 位的 getifaddrs，或者反过来）：
            // 两个数对不上，硬比出来的会是几个 GB 的假流量。这一秒的增量记 0，下一秒就又对上了
            guard sample.is64Bit == previous.is64Bit else { continue }
            let use64 = sample.is64Bit
            let inDelta = delta(sample.inBytes, previous.inBytes, is64Bit: use64)
            let outDelta = delta(sample.outBytes, previous.outBytes, is64Bit: use64)
            fallbackInSum &+= inDelta
            fallbackOutSum &+= outDelta
            if !isVirtualTunnelOrBridge(sample.name) {
                inSum &+= inDelta
                outSum &+= outDelta
                if inDelta > 0 || outDelta > 0 { hasPhysicalTraffic = true }
            }
            rates.append(InterfaceRate(
                name: sample.name,
                inRate: Double(inDelta) / seconds,
                outRate: Double(outDelta) / seconds,
                totalIn: inDelta,
                totalOut: outDelta
            ))
        }

        // 若没有物理网卡产生流量而仅虚拟接口有流量（罕见场景），退回全量汇总
        let totalIn = hasPhysicalTraffic ? inSum : (inSum > 0 || outSum > 0 ? inSum : fallbackInSum)
        let totalOut = hasPhysicalTraffic ? outSum : (inSum > 0 || outSum > 0 ? outSum : fallbackOutSum)
        return Diff(
            inRate: Double(totalIn) / seconds,
            outRate: Double(totalOut) / seconds,
            inBytes: totalIn,
            outBytes: totalOut,
            interfaces: rates
        )
    }
}
