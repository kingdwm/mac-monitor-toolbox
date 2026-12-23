import Foundation
import Metal
import simd

/// 一键烤机：所有 CPU 核心跑"向量乘加 + 内存流式读写"的混合负载，GPU 同时跑计算着色器，两边一起跑满。
/// 负载都在后台线程里，每隔几毫秒看一次运行代号（runID），快速停启也不会残留旧线程。
final class StressTest {
    enum StopReason: String {
        case manual = "手动停止"
        case timeout = "时间到"
        case overheated = "温度达到上限，自动停止"
    }

    struct Report: Equatable {
        let seconds: TimeInterval
        let reason: StopReason
        let peakCpuMW: Int
        let peakGpuMW: Int
        let peakCpuTemp: Double?
        let peakGpuTemp: Double?
        /// 整机功率峰值，单位 W；没有这个传感器的机型为 nil
        let peakSystemPower: Double?
        /// 风扇转速峰值，单位 RPM；没有风扇的机型为 0
        let peakFanRPM: Int
    }

    /// 温度达到这个值并持续几秒就自动停（由 MonitorModel 每秒检查）。
    static let temperatureLimit: Double = 105
    /// CPU 线程数：每个逻辑核心一个
    static let cpuThreads = max(1, ProcessInfo.processInfo.activeProcessorCount)
    /// 每个线程流式读写的缓冲区：16 MB，基本留在缓存里，带宽大但不冲内存
    private static let bufferBytes = 16 << 20

    private let lock = NSLock()
    /// 当前活跃的烤机代号；0 表示已停止。每次 start 递增，防止快速 stop + start 让旧线程漏停叠加运行
    private var activeRunID: UInt64 = 0
    private var nextRunID: UInt64 = 1
    /// 各线程把算出来的数累加到这里，编译器就不能把负载判定为无用
    private var sink: Double = 0
    private var _gpuAvailable = true

    /// GPU 不可用（没有 Metal 设备或着色器编译失败）时只有 CPU 在跑
    var gpuAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _gpuAvailable
    }

    private func setGPUAvailable(_ available: Bool) {
        lock.lock()
        _gpuAvailable = available
        lock.unlock()
    }

    private func isRunning(_ runID: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeRunID == runID
    }

    private func addSink(_ value: Double) {
        lock.lock()
        sink += value
        lock.unlock()
    }

    /// 开始负载。分配新的 runID，旧代号的线程自然退出。
    func start() {
        lock.lock()
        let runID = nextRunID
        nextRunID &+= 1
        if nextRunID == 0 { nextRunID = 1 }
        activeRunID = runID
        lock.unlock()

        for index in 0..<StressTest.cpuThreads {
            let thread = Thread { [weak self] in self?.burnCPU(seed: Float(index), runID: runID) }
            thread.name = "com.damowangking.powerbar.burn.cpu"
            // 比界面的优先级低一级，烤机时主窗口还能操作
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        let gpu = Thread { [weak self] in self?.burnGPU(runID: runID) }
        gpu.name = "com.damowangking.powerbar.burn.gpu"
        gpu.qualityOfService = .userInitiated
        gpu.start()
    }

    func stop() {
        lock.lock()
        activeRunID = 0
        lock.unlock()
    }

    // MARK: - CPU

    private func burnCPU(seed: Float, runID: UInt64) {
        let count = StressTest.bufferBytes / MemoryLayout<SIMD4<Float>>.stride
        let buffer = UnsafeMutablePointer<SIMD4<Float>>.allocate(capacity: count)
        buffer.initialize(repeating: .zero, count: count)
        defer { buffer.deallocate() }
        for index in 0..<count {
            buffer[index] = SIMD4<Float>(repeating: Float(index % 4096) * 1e-6 + seed)
        }

        let factor = SIMD4<Float>(repeating: 1.0000001)
        let increment = SIMD4<Float>(repeating: 0.3)
        let shrink = SIMD4<Float>(repeating: 1e-4)
        let bump = SIMD4<Float>(repeating: 1.0000001)
        var a = SIMD4<Float>(repeating: 0.1)
        var b = SIMD4<Float>(repeating: 0.2)
        var c = SIMD4<Float>(repeating: 0.3)
        var d = SIMD4<Float>(repeating: 0.4)
        var local: Double = 0

        while isRunning(runID) {
            // 向量乘加：四条互不依赖的链，占满浮点流水线
            for _ in 0..<6000 {
                a = a * factor + increment
                b = b * factor + increment
                c = c * factor + increment
                d = d * factor + increment
            }
            // 缩回去，免得数值一路涨到溢出
            a = a * shrink
            b = b * shrink
            c = c * shrink
            d = d * shrink

            // 内存流式读写
            var sum = SIMD4<Float>.zero
            for index in 0..<count {
                let value = buffer[index]
                sum += value
                buffer[index] = value * bump
            }
            local += Double(sum.x + sum.y + sum.z + sum.w) + Double(a.x + b.y + c.z + d.w)
        }
        addSink(local)
    }

    // MARK: - GPU

    /// 计算着色器：每个线程做一大段"乘加 + 开方"，所有 GPU 核心一起跑
    private static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void burn(device float *out [[buffer(0)]], uint id [[thread_position_in_grid]]) {
        float4 a = float4(id) * 0.001;
        float4 b = float4(0.3, 0.5, 0.7, 0.9);
        for (int i = 0; i < 20000; i++) {
            a = fma(a, 1.0000001, 0.3);
            b = sqrt(b + 1.0) * 0.999;
            a.x += b.y * 1e-7;
        }
        out[id % 4096] = a.x + a.y + a.z + a.w + b.x;
    }
    """

    private func burnGPU(runID: UInt64) {
        autoreleasepool {
            guard let device = MTLCreateSystemDefaultDevice(),
                  let queue = device.makeCommandQueue(),
                  let library = try? device.makeLibrary(source: StressTest.kernelSource, options: nil),
                  let function = library.makeFunction(name: "burn"),
                  let pipeline = try? device.makeComputePipelineState(function: function),
                  let output = device.makeBuffer(length: 4096 * 4, options: .storageModeShared) else {
                setGPUAvailable(false)
                return
            }
            let threads = pipeline.maxTotalThreadsPerThreadgroup
            while isRunning(runID) {
                autoreleasepool {
                    guard let command = queue.makeCommandBuffer(),
                          let encoder = command.makeComputeCommandEncoder() else { return }
                    encoder.setComputePipelineState(pipeline)
                    encoder.setBuffer(output, offset: 0, index: 0)
                    // 4096 组，每组满额线程：一次派发就是一大块活，GPU 不会闲着
                    encoder.dispatchThreadgroups(MTLSize(width: 4096, height: 1, depth: 1),
                                                 threadsPerThreadgroup: MTLSize(width: threads, height: 1, depth: 1))
                    encoder.endEncoding()
                    command.commit()
                    // 等这一块做完再派下一块，在途的命令缓冲始终只有一个
                    command.waitUntilCompleted()
                }
            }
        }
    }
}
