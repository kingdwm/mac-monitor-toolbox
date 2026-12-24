import Foundation

/// "释放内存"，分两步：
/// 1. 让 root 守护进程执行 purge，把文件缓存还给系统；
/// 2. 短暂申请大量内存制造压力，促使系统把各 App 闲置的内存压缩掉，然后立即释放申请的内存。
/// 全程不结束任何进程；出现内存压力告警、开始换页或达到上限就停手。
enum MemoryReclaimer {
    struct Report {
        let before: MemoryInfo
        /// nil 表示没执行清理文件缓存（没要求、守护进程没在跑或没响应）
        let afterPurge: MemoryInfo?
        /// nil 表示没执行压缩
        let compaction: MemoryCompactor.Outcome?
        let after: MemoryInfo
        let seconds: Double
    }

    /// App 往这里放一个空文件，守护进程看到后执行 purge
    static let requestPath = "/tmp/powerbar-purge.request"
    /// 守护进程执行完 purge 的时间戳（epoch 秒）
    static let donePath = "/usr/local/var/powerbar/purge.done"

    static func release(purge: Bool, compact: Bool, completion: @escaping (Report) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let start = Date()
            let before = MemoryReader.read()
            let purged = purge && requestPurge()
            let afterPurge = purged ? MemoryReader.read() : nil
            let compaction = compact ? MemoryCompactor.run() : nil
            let after = MemoryReader.read()
            let report = Report(before: before, afterPurge: afterPurge, compaction: compaction, after: after,
                                seconds: Date().timeIntervalSince(start))
            DispatchQueue.main.async { completion(report) }
        }
    }

    /// 投递请求并等守护进程执行完；守护进程没在跑或 15 秒内没响应就清理残留请求并返回 false
    private static func requestPurge() -> Bool {
        let request = Date()
        guard (try? "".write(toFile: requestPath, atomically: true, encoding: .utf8)) != nil else { return false }
        let deadline = request.addingTimeInterval(15)
        while Date() < deadline {
            if !FileManager.default.fileExists(atPath: requestPath),
               let done = modificationDate(donePath), done >= request.addingTimeInterval(-0.05) {
                return true
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        try? FileManager.default.removeItem(atPath: requestPath)
        return false
    }

    private static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}

/// 用"短暂申请大量内存"的方式促使系统压缩闲置内存。
enum MemoryCompactor {
    struct Outcome {
        /// 一共申请了多少
        var allocated: UInt64 = 0
        /// 过程中内存压力升到的最高等级（1 正常，2 警告，4 严重）
        var maxPressure = 1
        /// 为什么停止继续申请
        var reason = "达到上限"
    }

    /// 最多申请物理内存的比例，夹在 5%…90% 之间；POWERBAR_COMPACT_CAP 环境变量可以在调试时调低
    static var capFraction: Double {
        let parsed = ProcessInfo.processInfo.environment["POWERBAR_COMPACT_CAP"].flatMap { Double($0) } ?? 0.5
        // 环境变量写成 nan、inf、负数的话，往下换算成整数会直接崩
        return parsed.isFinite ? min(max(parsed, 0.05), 0.9) : 0.5
    }

    static let chunkSize = 128 * 1024 * 1024

    static func run() -> Outcome {
        var outcome = Outcome()
        let pageSize = Int(MemoryReader.pageSize)
        let cap = UInt64(Double(MemoryReader.totalMemory) * capFraction)
        let baseline = MemoryReader.read()
        var blocks: [UnsafeMutableRawPointer] = []
        defer { blocks.forEach { munmap($0, chunkSize) } }

        // 阶段 1：一块一块地申请并写入（确保真的占用物理内存），直到出现内存压力告警、
        // 开始换页、空闲见底、达到上限或超时
        let deadline = Date().addingTimeInterval(30)
        while outcome.allocated < cap && Date() < deadline {
            guard let block = mmap(nil, chunkSize, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
                  block != MAP_FAILED else {
                outcome.reason = "内存申请失败"
                break
            }
            blocks.append(block)
            outcome.allocated += UInt64(chunkSize)
            var offset = 0
            while offset < chunkSize {
                block.storeBytes(of: UInt8(0xA5), toByteOffset: offset, as: UInt8.self)
                offset += pageSize
            }
            let now = MemoryReader.read()
            outcome.maxPressure = max(outcome.maxPressure, now.pressureLevel)
            if now.pressureLevel >= 2 {
                outcome.reason = "出现内存压力告警"
                break
            }
            if now.swapouts > baseline.swapouts {
                outcome.reason = "系统开始换页"
                break
            }
            if now.free < 512 * 1024 * 1024 {
                outcome.reason = "空闲内存见底"
                break
            }
        }
        if outcome.allocated >= cap { outcome.reason = "达到上限" }

        // 阶段 2：保持占用几秒，让系统趁机把闲置内存压缩掉；压力升到"严重"或开始换页就立即收手
        let holdEnd = Date().addingTimeInterval(3)
        while Date() < holdEnd {
            let now = MemoryReader.read()
            outcome.maxPressure = max(outcome.maxPressure, now.pressureLevel)
            if now.pressureLevel >= 4 || now.swapouts > baseline.swapouts { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return outcome
    }
}
