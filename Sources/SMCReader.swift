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

/// 通过 AppleSMC 用户客户端读 SMC 键：芯片里的温度传感器（逐核心、GPU、内存、硬盘）、风扇转速等。不需要 root。
/// 只能始终在同一条串行队列上调用。
final class SMCReader {
    private enum Command: UInt8 {
        case readBytes = 5
        case readIndex = 8
        case readKeyInfo = 9
    }

    private var conn: io_connect_t = 0
    /// 键的类型和长度不会变，第一次读到后缓存
    private var keyInfo: [UInt32: (size: UInt32, type: UInt32)] = [:]

    init?() {
        guard SMCKeyData.isLayoutValid else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSMC"), &iterator) == KERN_SUCCESS else { return nil }
        let device = IOIteratorNext(iterator)
        IOObjectRelease(iterator)
        guard device != 0 else { return nil }
        let status = IOServiceOpen(device, mach_task_self_, 0, &conn)
        IOObjectRelease(device)
        guard status == KERN_SUCCESS else { return nil }
    }

    deinit {
        if conn != 0 { IOServiceClose(conn) }
    }

    static func code(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    static func name(_ code: UInt32) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }, encoding: .ascii) ?? ""
    }

    /// 读一个键并换算成数值。键不存在、读失败或者值是 0（这台机器上没有这个传感器）时返回 nil。
    func value(_ key: String) -> Double? {
        guard let entry = raw(key) else { return nil }
        let bytes = entry.bytes
        switch entry.type {
        case "flt ", "ioft":
            // Apple 芯片上的浮点键是小端 Float32
            let float = bytes.withUnsafeBytes { $0.load(as: Float32.self) }
            guard float.isFinite else { return nil }
            return Double(float)
        case "ui8 ": return Double(bytes[0])
        case "ui16": return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case "ui32": return Double(bytes.prefix(4).reduce(0) { $0 << 8 | UInt32($1) })
        case "si32": return Double(Int32(bitPattern: bytes.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }))
        case "sp78": return Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        case "fpe2": return Double((Int(bytes[0]) << 6) + (Int(bytes[1]) >> 2))
        default: return nil
        }
    }

    /// 读一个键的原始字节
    func raw(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard key.utf8.count == 4, conn != 0 else { return nil }
        let code = SMCReader.code(key)
        var input = SMCKeyData()
        input.key = code
        if let info = keyInfo[code] {
            input.keySize = info.size
        } else {
            input.data8 = Command.readKeyInfo.rawValue
            guard let output = call(&input), output.result == 0, output.keySize > 0, output.keySize <= 32 else { return nil }
            keyInfo[code] = (output.keySize, output.keyType)
            input.keySize = output.keySize
        }
        input.data8 = Command.readBytes.rawValue
        guard let output = call(&input), output.result == 0 else { return nil }
        let bytes = withUnsafeBytes(of: output.bytes) { Array($0) }
        // 全 0 表示这台机器上没有这个传感器
        guard bytes.prefix(Int(input.keySize)).contains(where: { $0 != 0 }) else { return nil }
        return (SMCReader.name(keyInfo[code]!.type), Array(bytes.prefix(Int(input.keySize))))
    }

    /// 按序号列出全部键名
    func allKeys() -> [String] {
        guard let count = value("#KEY") else { return [] }
        var keys: [String] = []
        for index in 0..<Int(count) {
            var input = SMCKeyData()
            input.data8 = Command.readIndex.rawValue
            input.data32 = UInt32(index)
            if let output = call(&input), output.result == 0 {
                keys.append(SMCReader.name(output.key))
            }
        }
        return keys
    }

    private func call(_ input: inout SMCKeyData) -> SMCKeyData? {
        var output = SMCKeyData()
        var size = SMCKeyData.stride
        let status = IOConnectCallStructMethod(conn, 2, &input, SMCKeyData.stride, &output, &size)
        return status == KERN_SUCCESS ? output : nil
    }
}
