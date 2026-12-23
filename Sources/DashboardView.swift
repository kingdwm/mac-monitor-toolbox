import AppKit
import Charts
import SwiftUI

struct DashboardView: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: Updater
    @AppStorage("pb.chartRange") private var chartRange = 120
    // 由 DashboardView 持有，保证提示条里的状态不会在每秒刷新时被重置
    private let installState = InstallState()

    var body: some View {
        ScrollView {
            DashboardContent(model: model, settings: settings, updater: updater, installState: installState, chartRange: $chartRange)
        }
        .frame(minWidth: 760, minHeight: 600)
    }
}

/// 主窗口的全部内容（不含滚动容器，方便离屏渲染成图片）
struct DashboardContent: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: Updater
    @ObservedObject var installState: InstallState
    @Binding var chartRange: Int
    /// 调试用：环境变量 POWERBAR_CARDS=power,memory,temp,stress,network,settings 只显示列出的卡片，
    /// 用来逐块排查主窗口的 CPU 占用；没设时全部显示
    private static let visibleCards = ProcessInfo.processInfo.environment["POWERBAR_CARDS"]
        .map { Set($0.split(separator: ",").map(String.init)) }

    var body: some View {
        VStack(spacing: 16) {
            header
            if !model.powerFresh {
                DaemonBanner(model: model, state: installState)
            }
            UpdateBanner(updater: updater)
            HStack(alignment: .top, spacing: 16) {
                if shows("power") { PowerCard(model: model, range: chartRange) }
                if shows("memory") { MemoryCard(model: model, range: chartRange) }
            }
            if shows("temp") { TemperatureCard(model: model, range: chartRange) }
            if shows("stress") { StressCard(model: model) }
            if shows("network") { NetworkCard(model: model, range: chartRange) }
            if shows("settings") { SettingsCard(model: model, settings: settings, updater: updater) }
            AppFooter()
        }
        .padding(20)
    }

    private func shows(_ card: String) -> Bool {
        Self.visibleCards?.contains(card) ?? true
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("PowerBar").font(.largeTitle.bold())
                Text("CPU/GPU 功率、频率与温度 · 每个核心的频率与温度 · 整机功率 · 内存 · 网络 · 一键烤机").font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            status
            SegmentedTabs(options: [120, 600, 1800],
                          title: { $0 == 120 ? "2 分钟" : $0 == 600 ? "10 分钟" : "30 分钟" },
                          selection: $chartRange)
                .frame(width: 230)
                .help("曲线显示最近多长时间的数据")
        }
    }

    /// 右上角的状态：烤机时红灯一明一暗，平时是静止的绿点
    @ViewBuilder private var status: some View {
        if model.stressRunning {
            StatusPill(text: "烤机 \(Fmt.clock(model.stressElapsed))", color: .red)
        } else if model.powerFresh {
            StatusPill(text: "守护进程运行中", color: .green, active: false)
        } else {
            StatusPill(text: "守护进程未运行", color: .orange, active: false)
        }
    }
}

// MARK: - 通用零件

private struct Card<Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(tint)
                Text(title).font(.headline)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

private func tile(_ title: String, _ value: String, _ color: Color) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.caption).foregroundColor(.secondary)
        ValueText(text: value, color: color, font: .system(size: 22, weight: .semibold, design: .rounded))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(10)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
}

private func fact(_ label: String, _ value: String) -> some View {
    HStack(spacing: 4) {
        Text(label).font(.caption).foregroundColor(.secondary)
        Text(value).font(.caption).monospacedDigit()
    }
}

/// 曲线横轴：按所选范围决定每格几分钟
private func timeAxis(range: Int) -> some AxisContent {
    AxisMarks(values: .stride(by: .minute, count: max(1, range / 120))) { _ in
        AxisGridLine()
        AxisValueLabel()
    }
}

/// 纵轴上限：向上取整到 1 / 2 / 5 × 10ⁿ，这样曲线贴着顶部又不至于刻度难看
private func niceCeil(_ value: Double) -> Double {
    guard value > 0 else { return 1 }
    let magnitude = pow(10, floor(log10(value)))
    let normalized = value / magnitude
    let nice = [1.0, 2, 5, 10].first { $0 >= normalized } ?? 10
    return nice * magnitude
}

/// 频率柱的纵轴参考值（MHz）；固定下来柱子高度才稳定
private let coreFrequencyScale = 5000.0

// MARK: - 功率与频率

private struct PowerCard: View {
    @ObservedObject var model: MonitorModel
    let range: Int

    var body: some View {
        Card(title: "功率与频率", symbol: "bolt.fill", tint: .orange) {
            // 第一行是芯片里的三块和它们的合计；第二行开头两个是"芯片合计 + 其他功率 = 整机功率"
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                tile("CPU 功率", model.cpuMW.map(Fmt.watts) ?? "—", .orange)
                tile("GPU 功率", model.gpuMW.map(Fmt.watts) ?? "—", .green)
                tile("ANE 功率", model.powerFresh ? Fmt.watts(model.power?.aneMW ?? 0) : "—", .purple)
                tile("芯片合计", model.chipMW.map(Fmt.watts) ?? "—", .primary)
                    .help("CPU + GPU + ANE 的功耗，也就是芯片这一部分的合计")
                // 整机功率只有台式机的 SMC 里才有
                if model.systemPower != nil {
                    tile("其他功率", model.otherPower.map { Fmt.watts(Int($0 * 1000)) } ?? "—", .gray)
                        .help("整机功率减去 CPU、GPU、ANE：内存、硬盘、风扇和芯片其余部分的功耗")
                    tile("整机功率", model.systemPower.map { Fmt.watts(Int($0 * 1000)) } ?? "—", .purple)
                        .help("机器内部传感器报的整个机器的功耗。芯片合计 + 其他功率 = 整机功率；它不是插座上的市电功率")
                }
                tile("CPU 频率", model.cpuMHz.map(Fmt.freq) ?? "—", .orange)
                tile("GPU 频率", model.gpuMHz.map(Fmt.freq) ?? "—", .green)
            }
            HStack(spacing: 16) {
                fact("热压力", model.power?.thermal ?? "—")
                fact("GPU 活跃", model.powerFresh ? "\(Int((model.power?.gpuActive ?? 0).rounded()))%" : "—")
            }
            cores
            chart
        }
    }

    /// 每个核心一根频率柱，按所属核心簇着色
    private var cores: some View {
        let cores = model.cores
        let rows = stride(from: 0, to: cores.count, by: 9).map { Array(cores[$0..<min($0 + 9, cores.count)]) }
        return VStack(alignment: .leading, spacing: 6) {
            Text("每个核心的频率 (MHz)").font(.caption).foregroundColor(.secondary)
            // 核心簇汇总：活跃频率 · 活跃时间占比
            HStack(spacing: 14) {
                ForEach(model.power?.clusters ?? []) { cluster in
                    HStack(spacing: 4) {
                        Circle().fill(clusterColor(cluster.name)).frame(width: 7, height: 7)
                        Text("\(cluster.name) \(Fmt.freq(cluster.mhz)) · \(Int(cluster.active.rounded()))%")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .help("\(cluster.name) 簇：活跃频率 \(Fmt.freq(cluster.mhz))，活跃时间占比 \(Int(cluster.active.rounded()))%")
                }
            }
            VStack(spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 4) {
                        ForEach(row) { core in
                            CoreCell(core: core)
                        }
                    }
                }
            }
        }
    }

    private var chart: some View {
        let cpu = model.series(model.cpuHistory, seconds: range)
        let gpu = model.series(model.gpuHistory, seconds: range)
        let top = niceCeil(max(cpu.compactMap(\.value).max() ?? 0, gpu.compactMap(\.value).max() ?? 0, 0.2) * 1.15)
        return Chart {
            ForEach(cpu) { point in
                LineMark(x: .value("时间", point.time), y: .value("功率", point.value), series: .value("系列", "CPU 功率"))
                    .foregroundStyle(by: .value("系列", "CPU 功率"))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            ForEach(gpu) { point in
                LineMark(x: .value("时间", point.time), y: .value("功率", point.value), series: .value("系列", "GPU 功率"))
                    .foregroundStyle(by: .value("系列", "GPU 功率"))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .chartForegroundStyleScale(["CPU 功率": Color.orange, "GPU 功率": Color.green])
        .chartXScale(domain: Date().addingTimeInterval(-Double(range))...Date())
        .chartYScale(domain: 0...top)
        .chartXAxis { timeAxis(range: range) }
        .chartYAxisLabel("W")
        .chartLegend(position: .topLeading, alignment: .leading, spacing: 12)
        .frame(height: 170)
    }
}

/// 一个核心：上面是频率（MHz），中间是频率柱，下面是核心编号；悬停显示活跃占比
private struct CoreCell: View {
    let core: CoreFreq

    var body: some View {
        VStack(spacing: 3) {
            Text(String(core.mhz))
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule()
                    .fill(clusterColor(core.cluster))
                    .frame(height: max(3, 34 * CGFloat(core.mhz) / coreFrequencyScale))
            }
            .frame(width: 12, height: 34)
            Text("\(core.index)")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .help("核心 \(core.index) · \(core.cluster) 簇 · \(Fmt.freq(core.mhz)) · 活跃 \(String(format: "%.0f", core.active))%")
    }
}

// MARK: - 温度

/// 温度柱的满量程（°C）：读数除以它得到柱子的高度
private let temperatureScale = 110.0

private struct TemperatureCard: View {
    @ObservedObject var model: MonitorModel
    let range: Int

    var body: some View {
        Card(title: "温度", symbol: "thermometer.medium", tint: .red) {
            if model.sensors.isEmpty {
                Text("读不到温度传感器。温度来自机器内部的传感器，由 App 直接读取，不需要守护进程。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                HStack(spacing: 8) {
                    tile("CPU", model.cpuTemp.map(Fmt.temp) ?? "—", model.cpuTemp.map(heatColor) ?? .primary)
                    tile("CPU 最高", model.cpuMaxTemp.map(Fmt.temp) ?? "—", model.cpuMaxTemp.map(heatColor) ?? .primary)
                    tile("GPU", model.gpuTemp.map(Fmt.temp) ?? "—", model.gpuTemp.map(heatColor) ?? .primary)
                    tile("内存", model.memoryTemp.map(Fmt.temp) ?? "—", model.memoryTemp.map(heatColor) ?? .primary)
                    tile("硬盘", model.ssdTemp.map(Fmt.temp) ?? "—", .primary)
                }
                if !model.coreTemps.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("每个核心的温度 (°C)").font(.caption).foregroundColor(.secondary)
                        CoreTempGrid(temps: model.coreTemps)
                    }
                }
                chart
                HStack(spacing: 16) {
                    if let hottest = model.hottestCore, let value = hottest.value {
                        fact("最热", "\(hottest.label) \(Fmt.temp(value))")
                    }
                    if let gpuMax = model.gpuMaxTemp { fact("GPU 最高", Fmt.temp(gpuMax)) }
                    if let memoryMax = model.maxTemp(of: .memory) { fact("内存最高", Fmt.temp(memoryMax)) }
                    if !model.fans.isEmpty {
                        fact("风扇", model.fans.enumerated().map { "\($0.offset + 1) 号 \(String($0.element)) RPM" }.joined(separator: " · "))
                    }
                }
                Text("CPU 温度是各核心传感器的平均，GPU、内存同理；核心编号是传感器自己的顺序，苹果没有公开传感器和核心的对应关系。70 °C 起偏热变橙，90 °C 起过热变红。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    /// CPU / GPU 温度曲线。纵轴从 20 °C 起；上限按 20 °C 一档向上取整并留 5 °C 余量，
    /// 免得读数在档位边界附近抖动时曲线每秒重新缩放一次（那样很费 CPU）。
    private var chart: some View {
        let cpu = model.series(model.cpuTempHistory, seconds: range)
        let gpu = model.series(model.gpuTempHistory, seconds: range)
        let highest = (cpu + gpu).map(\.value).max() ?? 0
        let top = max(40, ceil((highest + 5) / 20) * 20)
        return Chart {
            ForEach(cpu) { point in
                LineMark(x: .value("时间", point.time), y: .value("温度", point.value), series: .value("系列", "CPU"))
                    .foregroundStyle(by: .value("系列", "CPU"))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            ForEach(gpu) { point in
                LineMark(x: .value("时间", point.time), y: .value("温度", point.value), series: .value("系列", "GPU"))
                    .foregroundStyle(by: .value("系列", "GPU"))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .chartForegroundStyleScale(["CPU": Color.orange, "GPU": Color.green])
        .chartXScale(domain: Date().addingTimeInterval(-Double(range))...Date())
        .chartYScale(domain: 20...top)
        .chartXAxis { timeAxis(range: range) }
        .chartYAxisLabel("°C")
        .chartLegend(position: .topLeading, alignment: .leading, spacing: 12)
        .frame(height: 170)
    }
}

/// 每个核心一格：温度、一根按温度高低的柱、传感器编号。
/// 用一个 Canvas 画完，而不是每个核心一组视图（二十几组视图每秒重排，和曲线图叠在一起时主窗口要多占不少 CPU）。
private struct CoreTempGrid: View {
    let temps: [TemperatureSensor]

    private static let barHeight: CGFloat = 34
    private static let cellHeight: CGFloat = 62
    /// 每格至少这么宽
    private static let minimumCellWidth: CGFloat = 46

    var body: some View {
        // 一行放得下就一行，放不下就分两行
        ViewThatFits(in: .horizontal) {
            layout(columns: temps.count)
            layout(columns: max(1, (temps.count + 1) / 2))
        }
    }

    private func layout(columns: Int) -> some View {
        let rows = (temps.count + columns - 1) / columns
        return Canvas { context, size in
            let width = size.width / CGFloat(columns)
            for (index, sensor) in temps.enumerated() {
                draw(sensor, number: index + 1, width: width,
                     origin: CGPoint(x: CGFloat(index % columns) * width, y: CGFloat(index / columns) * Self.cellHeight), &context)
            }
        }
        .frame(width: CGFloat(columns) * Self.minimumCellWidth, height: CGFloat(rows) * Self.cellHeight)
        .accessibilityLabel(temps.map { "\($0.label) \(Fmt.temp($0.value ?? 0))" }.joined(separator: "，"))
    }

    private func draw(_ sensor: TemperatureSensor, number: Int, width: CGFloat, origin: CGPoint, _ context: inout GraphicsContext) {
        let value = sensor.value ?? 0
        let color = sensor.value.map(heatColor) ?? Color.secondary.opacity(0.3)
        let centerX = origin.x + width / 2
        context.draw(Text(sensor.value.map { String(format: "%.0f", $0) } ?? "—")
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundColor(color),
            at: CGPoint(x: centerX, y: origin.y), anchor: .top)
        let bar = CGRect(x: centerX - 6, y: origin.y + 17, width: 12, height: Self.barHeight)
        context.fill(Path(roundedRect: bar, cornerRadius: 6), with: .color(Color.primary.opacity(0.07)))
        let filled = Self.barHeight * CGFloat(min(value, temperatureScale) / temperatureScale)
        context.fill(Path(roundedRect: CGRect(x: bar.minX, y: bar.maxY - filled, width: 12, height: max(3, filled)), cornerRadius: 6),
                     with: .color(sensor.value.map(heatBarColor) ?? color))
        context.draw(Text(String(number)).font(.caption2).foregroundColor(.secondary),
                     at: CGPoint(x: centerX, y: origin.y + Self.cellHeight), anchor: .bottom)
    }
}

// MARK: - 烤机

private struct StressCard: View {
    @ObservedObject var model: MonitorModel
    // 与 Settings.stressSeconds 是同一个键，面板和右键菜单里的"烤机"按钮跟着这个时长走
    @AppStorage("pb.stress.seconds") private var stressSeconds = 300.0

    var body: some View {
        Card(title: "烤机", symbol: "flame", tint: .orange) {
            HStack(spacing: 12) {
                SegmentedTabs(options: [60.0, 300.0, 900.0, 1800.0, 0.0],
                              title: { $0 == 0 ? "一直跑" : Fmt.duration($0) },
                              selection: $stressSeconds, enabled: !model.stressRunning)
                    .frame(width: 400)
                Spacer()
                if model.stressRunning {
                    Button("停止") { model.stopStress() }
                } else {
                    Button("开始烤机") { model.startStress(seconds: Settings.stressDuration) }
                        .buttonStyle(.borderedProminent)
                }
            }
            if model.stressRunning {
                running
            } else {
                if let report = model.stressReport { reportView(report) }
                Text("让所有 CPU 核心和 GPU 同时满载，检验散热和稳定性。烤机时机器会变慢、风扇会转起来；温度连续 5 秒超过 \(Int(StressTest.temperatureLimit)) °C 会自动停止。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    /// 烤机中：进度、已运行时间，以及功率、温度、整机功率和风扇的当前值与峰值
    private var running: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if let duration = model.stressDuration {
                    ProgressView(value: min(1, model.stressElapsed / duration))
                } else {
                    ProgressView()
                }
                PulseDot(color: .red)
                Text("已运行 \(Fmt.clock(model.stressElapsed))" + (model.stressDuration.map { " / \(Fmt.clock($0))" } ?? ""))
                    .font(.callout)
                    .monospacedDigit()
            }
            HStack(spacing: 8) {
                statTile("CPU 功率", model.cpuMW.map(Fmt.watts) ?? "—", peak: Fmt.watts(model.stressPeakCpuMW), .orange)
                statTile("CPU 温度", model.cpuMaxTemp.map(Fmt.temp) ?? "—",
                         peak: model.stressPeakCpuTemp.map(Fmt.temp) ?? "—", model.cpuMaxTemp.map(heatColor) ?? .primary)
                statTile("GPU 功率", model.gpuMW.map(Fmt.watts) ?? "—", peak: Fmt.watts(model.stressPeakGpuMW), .green)
                statTile("GPU 温度", model.gpuMaxTemp.map(Fmt.temp) ?? "—",
                         peak: model.stressPeakGpuTemp.map(Fmt.temp) ?? "—", model.gpuMaxTemp.map(heatColor) ?? .primary)
                statTile("整机", model.systemPower.map { Fmt.watts(Int($0 * 1000)) } ?? "—",
                         peak: model.stressPeakSystemPower.map { Fmt.watts(Int($0 * 1000)) } ?? "—", .purple)
                statTile("风扇", model.fans.max().map { "\($0) RPM" } ?? "—",
                         peak: model.stressPeakFanRPM > 0 ? "\(model.stressPeakFanRPM) RPM" : "—", .primary)
            }
        }
    }

    private func reportView(_ report: StressTest.Report) -> some View {
        var parts = ["CPU 峰值 \(Fmt.watts(report.peakCpuMW))\(report.peakCpuTemp.map { " / " + Fmt.temp($0) } ?? "")",
                     "GPU 峰值 \(Fmt.watts(report.peakGpuMW))\(report.peakGpuTemp.map { " / " + Fmt.temp($0) } ?? "")"]
        if let power = report.peakSystemPower { parts.append("整机峰值 \(Fmt.watts(Int(power * 1000)))") }
        if report.peakFanRPM > 0 { parts.append("风扇最高 \(String(report.peakFanRPM)) RPM") }
        return VStack(alignment: .leading, spacing: 4) {
            Text("上次烤机：\(Fmt.duration(report.seconds))，\(report.reason.rawValue)").font(.callout)
            Text(parts.joined(separator: "，"))
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    /// 一个"标题 + 当前值 + 峰值"的格子
    private func statTile(_ title: String, _ value: String, peak: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundColor(.secondary)
            ValueText(text: value, color: color, font: .system(size: 22, weight: .semibold, design: .rounded))
            Text("峰值 " + peak)
                .font(.caption2)
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}

// MARK: - 内存

private struct MemoryCard: View {
    @ObservedObject var model: MonitorModel
    let range: Int

    var body: some View {
        Card(title: "内存", symbol: "memorychip", tint: .blue) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Fmt.bytes(model.mem.used))
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.blue)
                Text("/ \(Fmt.bytes(model.mem.total))").font(.caption).foregroundColor(.secondary)
                Spacer()
                Text("\(Int((model.mem.usedFraction * 100).rounded()))%")
                    .font(.title3)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
            stackedBar
            legend
            HStack {
                if model.mem.swapUsed > 0 {
                    Text("交换空间：\(Fmt.bytes(model.mem.swapUsed)) / \(Fmt.bytes(model.mem.swapTotal))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text("内存压力：\(model.mem.pressureName)")
                    .font(.caption)
                    .foregroundColor(model.mem.pressureLevel == 1 ? .secondary : .orange)
            }
            chart
            ReleaseControl(model: model)
        }
    }

    private var stackedBar: some View {
        GeometryReader { geometry in
            HStack(spacing: 2) {
                segment(model.mem.appMemory, .blue, width: geometry.size.width)
                segment(model.mem.wired, .indigo, width: geometry.size.width)
                segment(model.mem.compressed, .purple, width: geometry.size.width)
                segment(model.mem.cached, .teal, width: geometry.size.width)
                segment(model.mem.free, Color(nsColor: .systemGray), width: geometry.size.width)
            }
        }
        .frame(height: 14)
        .clipShape(Capsule())
    }

    private func segment(_ bytes: UInt64, _ color: Color, width: CGFloat) -> some View {
        let fraction = bytes.fraction(of: model.mem.total)
        return Rectangle().fill(color).frame(width: max(2, width * fraction))
    }

    private var legend: some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
            GridRow {
                legendItem("App 内存", model.mem.appMemory, .blue)
                legendItem("联动", model.mem.wired, .indigo)
            }
            GridRow {
                legendItem("已压缩", model.mem.compressed, .purple)
                legendItem("缓存", model.mem.cached, .teal)
            }
            GridRow {
                legendItem("空闲", model.mem.free, Color(nsColor: .systemGray))
                legendItem("可用（缓存 + 空闲）", model.mem.available, .primary)
            }
        }
    }

    private func legendItem(_ label: String, _ bytes: UInt64, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.caption).foregroundColor(.secondary)
            Text(Fmt.bytes(bytes)).font(.caption).monospacedDigit()
            Text("\(Int((bytes.fraction(of: model.mem.total) * 100).rounded()))%")
                .font(.caption2)
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
    }

    private var chart: some View {
        let points = model.series(model.memHistory, seconds: range) { $0 / 1e9 }
        return Chart {
            ForEach(points) { point in
                AreaMark(x: .value("时间", point.time), y: .value("已用", point.value))
                    .foregroundStyle(Color.blue.opacity(0.18))
                LineMark(x: .value("时间", point.time), y: .value("已用", point.value))
                    .foregroundStyle(Color.blue)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
        }
        .chartXScale(domain: Date().addingTimeInterval(-Double(range))...Date())
        .chartYScale(domain: 0...(Double(model.mem.total) / 1e9))
        .chartXAxis { timeAxis(range: range) }
        .chartYAxisLabel("GB")
        .frame(height: 170)
    }
}

private extension UInt64 {
    /// 占总量的比例
    func fraction(of total: UInt64) -> Double {
        total > 0 ? Double(self) / Double(total) : 0
    }
}

// MARK: - 网络

private struct NetworkCard: View {
    @ObservedObject var model: MonitorModel
    let range: Int

    var body: some View {
        Card(title: "网络", symbol: "network", tint: .teal) {
            HStack(spacing: 8) {
                tile("↓ 下载速率", Fmt.rate(model.netIn), .teal)
                tile("↑ 上传速率", Fmt.rate(model.netOut), .purple)
                tile("本次运行累计 ↓", Fmt.bytes(model.netInTotal), .secondary)
                tile("本次运行累计 ↑", Fmt.bytes(model.netOutTotal), .secondary)
            }
            chart
            if model.interfaces.isEmpty {
                Text("尚无流量").font(.caption).foregroundColor(.secondary)
            }
            ForEach(model.interfaces) { item in
                HStack {
                    Text(item.name).font(.callout).frame(width: 90, alignment: .leading)
                    Text("↓ \(Fmt.rate(item.inRate))").font(.callout).monospacedDigit().frame(width: 110, alignment: .leading)
                    Text("↑ \(Fmt.rate(item.outRate))").font(.callout).monospacedDigit().frame(width: 110, alignment: .leading)
                    Spacer()
                    Text("累计 ↓ \(Fmt.bytes(item.totalIn))   ↑ \(Fmt.bytes(item.totalOut))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private var chart: some View {
        let down = model.series(model.netInHistory, seconds: range) { $0 / 1e6 }
        let up = model.series(model.netOutHistory, seconds: range) { $0 / 1e6 }
        let top = niceCeil(max(down.compactMap(\.value).max() ?? 0, up.compactMap(\.value).max() ?? 0, 0.05) * 1.15)
        return Chart {
            ForEach(down) { point in
                LineMark(x: .value("时间", point.time), y: .value("速率", point.value), series: .value("方向", "↓ 下载"))
                    .foregroundStyle(by: .value("方向", "↓ 下载"))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            ForEach(up) { point in
                LineMark(x: .value("时间", point.time), y: .value("速率", point.value), series: .value("方向", "↑ 上传"))
                    .foregroundStyle(by: .value("方向", "↑ 上传"))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
        }
        .chartForegroundStyleScale(["↓ 下载": Color.teal, "↑ 上传": Color.purple])
        .chartXScale(domain: Date().addingTimeInterval(-Double(range))...Date())
        .chartYScale(domain: 0...top)
        .chartXAxis { timeAxis(range: range) }
        .chartYAxisLabel("MB/s")
        .chartLegend(position: .topLeading, alignment: .leading, spacing: 12)
        .frame(height: 170)
    }
}

// MARK: - 设置

private struct SettingsCard: View {
    // 这里不用 model 的任何读数；不加 @ObservedObject，模型每秒刷新时这张卡片就不重新计算
    let model: MonitorModel
    @ObservedObject var settings: SettingsStore
    @ObservedObject var updater: Updater
    // 菜单栏放不下、自动精简了的时候，"菜单栏显示"下面有一句提示
    @ObservedObject var statusLayout = StatusBarController.LayoutState.shared

    var body: some View {
        Card(title: "设置", symbol: "gearshape", tint: .gray) {
            MetricSwitches(settings: settings, title: "菜单栏显示",
                           extra: Binding(get: { Settings.statusSparkline }, set: { Settings.statusSparkline = $0 }),
                           extraTitle: "功率小曲线",
                           binding: MetricBinding.status)
            if let note = statusLayout.note {
                StatusFitNote(note: note)
            }
            MetricSwitches(settings: settings, title: "悬浮窗显示",
                           extra: Binding(get: { Settings.hudChart }, set: { Settings.hudChart = $0 }),
                           binding: MetricBinding.hud)
            HStack(spacing: 18) {
                Toggle("桌面悬浮窗", isOn: Binding(get: { Settings.hud }, set: { Settings.hud = $0 }))
                    .toggleStyle(.checkbox)
                Toggle("在程序坞显示图标", isOn: Binding(get: { Settings.dockIcon }, set: { Settings.dockIcon = $0 }))
                    .toggleStyle(.checkbox)
                    .help("关闭后只留在菜单栏，不占程序坞位置")
                Toggle("开机自动启动", isOn: Binding(get: { LaunchAgent.isEnabled }, set: { LaunchAgent.setEnabled($0) }))
                    .toggleStyle(.checkbox)
                    .help("登录后在后台启动，不打开主窗口")
            }
            Toggle("释放内存时压缩闲置内存", isOn: Binding(get: { Settings.releaseCompact }, set: { Settings.releaseCompact = $0 }))
                .toggleStyle(.checkbox)
                .help("关闭后只清理文件缓存；开启会短暂占用较多 CPU")
            HStack(spacing: 10) {
                Toggle("自动检查更新", isOn: Binding(get: { Settings.checkUpdates }, set: { Settings.checkUpdates = $0 }))
                    .toggleStyle(.checkbox)
                    .help("启动后和之后每 6 小时问一次 GitHub 上最新的版本号")
                Button(updater.isChecking ? "正在检查…" : "检查更新") { updater.check(manual: true) }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(updater.isChecking || updater.isBusy)
                Text(updater.statusLine)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .help("检查更新只连 GitHub（api.github.com、github.com 和它的资源服务器），只发一个带版本号的普通请求，不带这台机器的任何信息")
                Spacer()
            }
            Text("已用内存 = App 内存 + 联动 + 已压缩（活动监视器口径）。功率和频率来自 powermetrics 守护进程，是芯片的估算值；温度、风扇和整机功率来自机器内部的传感器，不需要守护进程。")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - 守护进程未安装时的提示

/// 提示条的状态（用 ObservableObject 而不是 @State：直接用 swiftc 编译时没有 @State 宏的插件）。
/// 由 DashboardView 持有，模型每秒刷新时这里的状态不会丢
final class InstallState: ObservableObject {
    /// 还没装过时的说明
    static let installHint = "安装需要管理员密码，只执行一次：把采集脚本放进 /usr/local/lib/powerbar，并注册为开机自启的系统服务。"
    @Published var installing = false
    /// 安装说明，或者上一次安装的结果（失败的原因在这里）
    @Published var message = InstallState.installHint
    /// 没有数据时查出来的原因（一句话）和完整报告
    @Published var diagnosis: String?
    @Published var report: DaemonDoctor.Report?
    @Published var copied = false
    private var diagnosing = false

    /// 没有数据时查一遍原因。数据出来了就不用查；已经有结论时只有 force 才重查（比如刚重装过）
    func diagnose(model: MonitorModel, force: Bool = false) {
        guard !diagnosing else { return }
        if model.powerFresh {
            diagnosis = nil
            report = nil
            return
        }
        guard force, !model.powerFresh else { return }
        diagnosing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let report = DaemonDoctor.run()
            DispatchQueue.main.async {
                self.diagnosing = false
                // 查的这一两秒里数据出来了就不要再显示旧结论
                guard !model.powerFresh else {
                    self.diagnosis = nil
                    self.report = nil
                    return
                }
                self.diagnosis = report.summary
                self.report = report
            }
        }
    }

    func copyReport() {
        guard let report else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report.summary + "\n\n" + report.text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.copied = false }
    }
}

private struct DaemonBanner: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var state: InstallState

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: state.diagnosis == nil ? "exclamationmark.triangle.fill" : "stethoscope")
                .font(.title2)
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("功率守护进程没有在出数据，功率和频率显示为 —").font(.callout)
                // 上一次安装的结果（失败时这里就是失败的原因）。查到了原因时，"安装需要密码"那句说明就不再重复，
                // 但失败信息一定要留着——v0.5.2 里查到的结论把"安装失败：…"顶掉了，结果看不出到底哪一步失败
                if state.diagnosis == nil || state.message != InstallState.installHint {
                    Text(state.message)
                        .font(.caption)
                        .textSelection(.enabled)
                        .lineLimit(10)
                }
                if let diagnosis = state.diagnosis {
                    Text(diagnosis)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if let report = state.report {
                    // 安装失败时上面的失败信息里已经带了日志的最后几行，这里就不重复
                    let brief = state.message == InstallState.installHint ? report.briefWithInstallLog : report.brief
                    Text(brief)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(9)
                }
            }
            Spacer()
            if state.installing {
                ProgressView().controlSize(.small)
            } else {
                if state.report != nil {
                    Button(state.copied ? "已拷贝" : "拷贝诊断信息") { state.copyReport() }
                        .controlSize(.small)
                        .help("把完整的诊断报告拷到剪贴板，方便发出来")
                }
                Button(state.diagnosis == nil ? "安装守护进程" : "重新安装守护进程") { install() }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.12)))
        .onAppear { state.diagnose(model: model, force: true) }
        .onChange(of: model.powerFresh) { _ in state.diagnose(model: model, force: true) }
    }

    private func install() {
        state.installing = true
        state.diagnosis = nil
        state.report = nil
        DaemonInstaller.install { result in
            state.installing = false
            switch result {
            case .success:
                model.tick()
                state.message = "守护进程已经装上并启动，正在等它出数据…"
                // 正常两三秒就有数据；等了还没有就查原因
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak model] in
                    guard let model else { return }
                    if !model.powerFresh { state.diagnose(model: model, force: true) }
                }
            case .cancelled:
                state.message = "已取消，没有做任何改动。"
            case .failure(let text):
                state.message = "安装失败：\(text)"
                state.diagnose(model: model, force: true)
            }
        }
    }
}
