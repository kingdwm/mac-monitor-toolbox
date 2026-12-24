import Foundation
import IOKit

/// 与 AppleSMC 用户客户端交换数据的 80 字节结构体。字段顺序和长度必须与内核一致，
/// 所以全部用定长整数平铺，不能嵌套结构体（Swift 按大小而不是步长排布字段，嵌套会错位，内核直接回"参数错误"）。
struct SMCKeyData {
    typealias Bytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                       UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                       UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                       UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

    var key: UInt32 = 0
    var versionMajor: UInt8 = 0
    var versionMinor: UInt8 = 0
    var versionBuild: UInt8 = 0
    var versionReserved: UInt8 = 0
    var versionRelease: UInt16 = 0
    var limitVersion: UInt16 = 0
    var limitLength: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
    var keySize: UInt32 = 0
    var keyType: UInt32 = 0
    var keyAttributes: UInt8 = 0
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes = Bytes(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    static let stride = MemoryLayout<SMCKeyData>.stride
    /// 内核只接受 80 字节；对不上说明编译器的排布变了，那就干脆不用 SMC
    static let isLayoutValid = stride == 80
}

/// 通过 AppleSMC 用户客户端读 SMC 键：芯片里的温度传感器（逐核心、GPU、内存、硬盘）、风扇转速、整机和充电功率等。不需要 root。
/// 只能始终在同一条串行队列上调用。
final class SMCReader {
    private enum Command: UInt8 {
        case readBytes = 5
        case readIndex = 8
        case readKeyInfo = 9
    }

    private struct KeyInfo {
        let size: UInt32
        let type: UInt32
    }

    // 预计算的 4 字符类型码，避免每次读键都在堆上拼 String
    private static let typeFlt = code("flt ")
    private static let typeIoft = code("ioft")
    private static let typeUi8 = code("ui8 ")
    private static let typeUi16 = code("ui16")
    private static let typeSi16 = code("si16")
    private static let typeUi32 = code("ui32")
    private static let typeSi32 = code("si32")
    private static let typeSp78 = code("sp78")
    private static let typeFpe2 = code("fpe2")

    private var conn: io_connect_t = 0
    /// 键的类型和长度不会变，查到过一次就缓存。查不到的不缓存，见 info(for:)
    private var keyInfo: [UInt32: KeyInfo] = [:]

    init?() {
        guard SMCKeyData.isLayoutValid else { return nil }
        guard openConnection() else { return nil }
    }

    deinit {
        if conn != 0 { IOServiceClose(conn) }
    }

    /// 休眠唤醒或内核连接异常后重新打开 AppleSMC 连接并刷新键缓存
    @discardableResult
    func reconnect() -> Bool {
        if conn != 0 {
            IOServiceClose(conn)
            conn = 0
        }
        keyInfo.removeAll(keepingCapacity: true)
        return openConnection()
    }

    private func openConnection() -> Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSMC"), &iterator) == KERN_SUCCESS else { return false }
        let device = IOIteratorNext(iterator)
        IOObjectRelease(iterator)
        guard device != 0 else { return false }
        let status = IOServiceOpen(device, mach_task_self_, 0, &conn)
        IOObjectRelease(device)
        return status == KERN_SUCCESS && conn != 0
    }

    static func code(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    static func name(_ code: UInt32) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }, encoding: .ascii) ?? ""
    }

    /// 检查一个键在当前机器的 SMC 中是否存在
    func hasKey(_ key: String) -> Bool {
        guard key.utf8.count == 4, conn != 0 else { return false }
        return info(for: Self.code(key)) != nil
    }

    /// 读一个键并换算成数值。allowZero 为 false 时全 0 字节视为无此传感器并返回 nil；
    /// 风扇转速（停转时 0 RPM）和直流输入功率（未插电时 0 W）传 allowZero: true。
    func value(_ key: String, allowZero: Bool = false) -> Double? {
        guard key.utf8.count == 4 else { return nil }
        return value(code: Self.code(key), allowZero: allowZero)
    }

    /// 按预先算好的 4 字节键码读取并解码，零堆内存分配。
    func value(code: UInt32, allowZero: Bool = false) -> Double? {
        guard conn != 0, let info = info(for: code) else { return nil }
        var input = SMCKeyData()
        input.key = code
        input.keySize = info.size
        input.data8 = Command.readBytes.rawValue
        guard let output = call(&input), output.result == 0 else { return nil }

        let size = Int(info.size)
        return withUnsafeBytes(of: output.bytes) { buffer -> Double? in
            if !allowZero {
                var nonZero = false
                for i in 0..<size where buffer[i] != 0 {
                    nonZero = true
                    break
                }
                guard nonZero else { return nil }
            }
            switch info.type {
            case Self.typeFlt, Self.typeIoft:
                // Apple 芯片上的浮点键是小端的。按这个键自己的长度解码：4 字节是 Float32，8 字节是 Float64
                if size >= 8 {
                    let double = buffer.loadUnaligned(as: Double.self)
                    guard double.isFinite else { return nil }
                    return double
                }
                guard size >= 4 else { return nil }
                let float = buffer.loadUnaligned(as: Float32.self)
                guard float.isFinite else { return nil }
                return Double(float)
            case Self.typeUi8:
                guard size >= 1 else { return nil }
                return Double(buffer[0])
            case Self.typeUi16:
                guard size >= 2 else { return nil }
                return Double(UInt16(buffer[0]) << 8 | UInt16(buffer[1]))
            case Self.typeSi16:
                guard size >= 2 else { return nil }
                return Double(Int16(bitPattern: UInt16(buffer[0]) << 8 | UInt16(buffer[1])))
            case Self.typeUi32:
                guard size >= 4 else { return nil }
                let raw = UInt32(buffer[0]) << 24 | UInt32(buffer[1]) << 16 | UInt32(buffer[2]) << 8 | UInt32(buffer[3])
                return Double(raw)
            case Self.typeSi32:
                guard size >= 4 else { return nil }
                let raw = UInt32(buffer[0]) << 24 | UInt32(buffer[1]) << 16 | UInt32(buffer[2]) << 8 | UInt32(buffer[3])
                return Double(Int32(bitPattern: raw))
            case Self.typeSp78:
                guard size >= 2 else { return nil }
                return Double(Int16(bitPattern: UInt16(buffer[0]) << 8 | UInt16(buffer[1]))) / 256
            case Self.typeFpe2:
                guard size >= 2 else { return nil }
                return Double((Int(buffer[0]) << 6) + (Int(buffer[1]) >> 2))
            default:
                return nil
            }
        }
    }

    /// 按小端 16 位整数读取 SMC 键（Apple 芯片的 B0AV / B0AC 等电池遥测键以小端存储）
    func littleEndianInt16(code: UInt32, signed: Bool, allowZero: Bool = true) -> Int? {
        guard conn != 0, let info = info(for: code), info.size >= 2 else { return nil }
        var input = SMCKeyData()
        input.key = code
        input.keySize = info.size
        input.data8 = Command.readBytes.rawValue
        guard let output = call(&input), output.result == 0 else { return nil }
        return withUnsafeBytes(of: output.bytes) { buffer -> Int? in
            if !allowZero, buffer[0] == 0, buffer[1] == 0 { return nil }
            let raw = UInt16(buffer[0]) | (UInt16(buffer[1]) << 8)
            return signed ? Int(Int16(bitPattern: raw)) : Int(raw)
        }
    }

    /// 读一个键的原始字节
    func raw(_ key: String, allowZero: Bool = false) -> (type: String, bytes: [UInt8])? {
        guard key.utf8.count == 4, conn != 0 else { return nil }
        let code = SMCReader.code(key)
        guard let info = info(for: code) else { return nil }
        var input = SMCKeyData()
        input.key = code
        input.keySize = info.size
        input.data8 = Command.readBytes.rawValue
        guard let output = call(&input), output.result == 0 else { return nil }
        let size = Int(info.size)
        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(size)) }
        if !allowZero {
            guard bytes.contains(where: { $0 != 0 }) else { return nil }
        }
        return (SMCReader.name(info.type), bytes)
    }

    /// 按序号列出全部键名
    func allKeys() -> [String] {
        guard let count = value("#KEY") else { return [] }
        let total = Int(count)
        var keys: [String] = []
        keys.reserveCapacity(total)
        for index in 0..<total {
            var input = SMCKeyData()
            input.data8 = Command.readIndex.rawValue
            input.data32 = UInt32(index)
            if let output = call(&input), output.result == 0 {
                keys.append(SMCReader.name(output.key))
            }
        }
        return keys
    }

    /// 查不到不记下来：SMC 偶尔会忙一下、或者刚唤醒时连不上，那一下的失败要是记成了"没有这个键"，
    /// 整机功率、风扇这些读数要等到下次重连才回来。缺的键每次多问一句内核，花不了多少时间
    private func info(for code: UInt32) -> KeyInfo? {
        if let cached = keyInfo[code] {
            return cached
        }
        var input = SMCKeyData()
        input.key = code
        input.data8 = Command.readKeyInfo.rawValue
        guard let output = call(&input), output.result == 0, output.keySize > 0, output.keySize <= 32 else {
            return nil
        }
        let entry = KeyInfo(size: output.keySize, type: output.keyType)
        keyInfo[code] = entry
        return entry
    }

    private func call(_ input: inout SMCKeyData) -> SMCKeyData? {
        var output = SMCKeyData()
        var size = SMCKeyData.stride
        let status = IOConnectCallStructMethod(conn, 2, &input, SMCKeyData.stride, &output, &size)
        return status == KERN_SUCCESS ? output : nil
    }
}
