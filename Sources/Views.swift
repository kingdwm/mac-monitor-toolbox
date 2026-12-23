import AppKit
import SwiftUI

// MARK: - 指标定义

/// 可以在菜单栏/悬浮窗里显示的指标，每一项在每个位置都能单独开关。
enum Metric: String, CaseIterable, Identifiable {
    case cpuPower, gpuPower, cpuFreq, gpuFreq, cpuTemp, gpuTemp, ssdTemp, systemPower, memory, network

    var id: String { rawValue }
    var statusKey: String { "pb.status.\(rawValue)" }
    var hudKey: String { "pb.hud.\(rawValue)" }

    var title: String {
        switch self {
        case .cpuPower: return "CPU 功率"
        case .gpuPower: return "GPU 功率"
        case .cpuFreq: return "CPU 频率"
        case .gpuFreq: return "GPU 频率"
        case .cpuTemp: return "CPU 温度"
        case .gpuTemp: return "GPU 温度"
        case .ssdTemp: return "硬盘温度"
        case .systemPower: return "整机功率"
        case .memory: return "内存"
        case .network: return "网络"
        }
    }

    /// v0.1 只有菜单栏四个开关，用的是这几个键
    var legacyStatusKey: String? {
        switch self {
        case .cpuPower: return "pb.showCPU"
        case .gpuPower: return "pb.showGPU"
        case .memory: return "pb.showRAM"
        case .network: return "pb.showNet"
        default: return nil
        }
    }

    /// 整机功率、硬盘温度这类读数不是每台机器都有；没有的时候菜单栏和悬浮窗里就不列出这一项
    func isAvailable(in model: MonitorModel) -> Bool {
        switch self {
        case .systemPower: return model.systemPower != nil
        case .ssdTemp: return model.ssdTemp != nil
        default: return true
        }
    }

    var color: Color {
        switch self {
        case .cpuPower, .cpuFreq: return .orange
        case .gpuPower, .gpuFreq: return .green
        case .cpuTemp, .gpuTemp, .ssdTemp: return .primary
        case .systemPower: return .purple
        case .memory: return .blue
        case .network: return .primary
        }
    }

    /// 温度项按冷热变色，其他项用固定颜色
    func displayColor(_ model: MonitorModel) -> Color {
        switch self {
        case .cpuTemp: return model.cpuTemp.map(heatColor) ?? color
        case .gpuTemp: return model.gpuTemp.map(heatColor) ?? color
        case .ssdTemp: return model.ssdTemp.map(heatColor) ?? color
        default: return color
        }
    }

    /// 完整写法，用于面板和悬浮窗
    func value(_ model: MonitorModel) -> String {
        switch self {
        case .cpuPower: return model.cpuMW.map(Fmt.watts) ?? "—"
        case .gpuPower: return model.gpuMW.map(Fmt.watts) ?? "—"
        case .cpuFreq: return model.cpuMHz.map(Fmt.freq) ?? "—"
        case .gpuFreq: return model.gpuMHz.map(Fmt.freq) ?? "—"
        case .cpuTemp: return model.cpuTemp.map(Fmt.temp) ?? "—"
        case .gpuTemp: return model.gpuTemp.map(Fmt.temp) ?? "—"
        case .ssdTemp: return model.ssdTemp.map(Fmt.temp) ?? "—"
        case .systemPower: return model.systemPower.map { Fmt.watts(Int($0 * 1000)) } ?? "—"
        case .memory: return "\(Fmt.bytes(model.mem.used)) / \(Fmt.bytes(model.mem.total))"
        case .network: return "↓ \(Fmt.rate(model.netIn))  ↑ \(Fmt.rate(model.netOut))"
        }
    }
}

func heatColor(_ celsius: Double) -> Color {
    switch Fmt.heat(celsius) {
    case .normal: return .primary
    case .warm: return .orange
    case .critical: return .red
    }
}

/// 温度柱的颜色：凉的时候是蓝的，文字则保持黑色
func heatBarColor(_ celsius: Double) -> Color {
    Fmt.heat(celsius) == .normal ? .blue : heatColor(celsius)
}

/// 指标开关的绑定（菜单栏、悬浮窗各一套）
enum MetricBinding {
    static func status(_ metric: Metric) -> Binding<Bool> {
        Binding(get: { Settings.statusEnabled(metric) }, set: { Settings.setStatus(metric, $0) })
    }

    static func hud(_ metric: Metric) -> Binding<Bool> {
        Binding(get: { Settings.hudEnabled(metric) }, set: { Settings.setHUD(metric, $0) })
    }
}

/// UserDefaults 一变就通知视图刷新（各指标的开关都存在 UserDefaults 里）。
final class SettingsStore: ObservableObject {
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.objectWillChange.send()
        }
    }
}

// MARK: - 共用控件

/// 一组指标开关，每行三个；extra 是附加在最后的一项（悬浮窗的"功率曲线"）
struct MetricSwitches: View {
    @ObservedObject var settings: SettingsStore
    let title: String
    var extra: Binding<Bool>? = nil
    let binding: (Metric) -> Binding<Bool>

    var body: some View {
        let items: [(String, Binding<Bool>)] = Metric.allCases.map { ($0.title, binding($0)) } + (extra.map { [("功率曲线", $0)] } ?? [])
        let rows = stride(from: 0, to: items.count, by: 3).map { start in Array(items[start..<min(start + 3, items.count)]) }
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, item in
                            Toggle(item.0, isOn: item.1)
                                .toggleStyle(.checkbox)
                                .controlSize(.small)
                                .font(.caption)
                        }
                    }
                }
            }
        }
    }
}

/// "释放内存"按钮和上一次的结果
struct ReleaseControl: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if model.releasing {
                ProgressView().controlSize(.small)
                Text("正在释放…").font(.caption).foregroundColor(.secondary)
            } else if let report = model.lastRelease {
                VStack(alignment: .leading, spacing: 2) {
                    Text("上次释放：已用 \(Fmt.bytes(report.before.used)) → \(Fmt.bytes(report.after.used))，空闲 \(Fmt.bytes(report.before.free)) → \(Fmt.bytes(report.after.free))，用时 \(String(format: "%.1f", report.seconds)) 秒")
                        .font(.caption)
                        .monospacedDigit()
                        .lineLimit(2)
                    Text(detail(report))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            } else {
                Text("清理文件缓存，并让系统压缩闲置的 App 内存；不结束任何进程。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("释放内存") { model.releaseMemory() }
                .controlSize(.small)
                .disabled(model.releasing)
                .help("先清理文件缓存（需要守护进程），再短暂申请内存促使系统压缩闲置内存")
        }
    }

    /// 上次释放做了哪几步、压缩那步是怎么停的
    private func detail(_ report: MemoryReclaimer.Report) -> String {
        var parts: [String] = []
        if report.afterPurge != nil {
            parts.append("已清理文件缓存")
        } else {
            parts.append("未清理文件缓存（需要守护进程）")
        }
        if let compaction = report.compaction {
            parts.append("压缩：申请到 \(Fmt.bytes(compaction.allocated)) 时\(compaction.reason)，已停手")
        } else {
            parts.append("未压缩闲置内存")
        }
        return parts.joined(separator: "；")
    }
}

// MARK: - 菜单栏下拉面板

struct PopoverView: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var settings: SettingsStore
    let onOpenDashboard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PowerSection(model: model)
            Divider()
            TemperatureSection(model: model)
            Divider()
            MemorySection(model: model)
            Divider()
            NetworkSection(model: model)
            Divider()
            controls
        }
        .padding(16)
        .frame(width: 360)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            MetricSwitches(settings: settings, title: "菜单栏显示", binding: MetricBinding.status)
            MetricSwitches(settings: settings, title: "悬浮窗显示",
                           extra: Binding(get: { Settings.hudChart }, set: { Settings.hudChart = $0 }),
                           binding: MetricBinding.hud)
            HStack(spacing: 18) {
                Toggle("桌面悬浮窗", isOn: Binding(get: { Settings.hud }, set: { Settings.hud = $0 }))
                    .toggleStyle(.checkbox)
                Toggle("开机自动启动", isOn: Binding(get: { LaunchAgent.isEnabled }, set: { LaunchAgent.setEnabled($0) }))
                    .toggleStyle(.checkbox)
            }
            HStack {
                Button("主窗口") { onOpenDashboard() }
                    .controlSize(.small)
                    .help("打开完整的仪表板窗口")
                Button("打开活动监视器") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                }
                .controlSize(.small)
                Spacer()
                StressButton(model: model)
                    .controlSize(.small)
                Button("退出 PowerBar") { NSApp.terminate(nil) }
                    .controlSize(.small)
            }
            Text("菜单栏全部关闭时只保留一个小图标。\n已用内存 = App 内存 + 联动 + 已压缩（活动监视器口径）。\n功率和频率来自 powermetrics 守护进程，是芯片的估算值；温度和整机功率来自机器内部的传感器。")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }
}

/// 一键烤机的按钮：没在烤时点一下开始（按上次选的时长，默认 5 分钟），烤的时候变成"停止"
struct StressButton: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        Button(model.stressRunning ? "停止烤机" : "烤机") {
            if model.stressRunning {
                model.stopStress()
            } else {
                model.startStress(seconds: Settings.stressDuration)
            }
        }
        .help(model.stressRunning ? "停止烤机" : "让 CPU 和 GPU 同时跑满（\(Settings.stressDuration.map { Fmt.duration($0) } ?? "手动停止")），看温度、功率和风扇的表现")
    }
}

private func sectionTitle(_ title: String) -> some View {
    Text(title).font(.headline)
}

private func valueFont() -> Font {
    .system(.title3, design: .rounded).weight(.semibold).monospacedDigit()
}

/// 一个"标题 + 数值"的小格
private func metricCell(_ label: String, _ value: String, _ color: Color) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(label).font(.caption).foregroundColor(.secondary)
        Text(value)
            .font(valueFont())
            .foregroundColor(color)
    }
}

struct TemperatureSection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("温度")
                Spacer()
                Text(model.sensors.isEmpty ? "○ 读不到温度传感器" : "● 机器内部的温度传感器")
                    .font(.caption)
                    .foregroundColor(model.sensors.isEmpty ? .secondary : .green)
            }
            HStack(spacing: 28) {
                metricCell("CPU", model.cpuTemp.map(Fmt.temp) ?? "—", model.cpuTemp.map(heatColor) ?? .primary)
                metricCell("CPU 最高", model.cpuMaxTemp.map(Fmt.temp) ?? "—", model.cpuMaxTemp.map(heatColor) ?? .primary)
                metricCell("GPU", model.gpuTemp.map(Fmt.temp) ?? "—", model.gpuTemp.map(heatColor) ?? .primary)
            }
            HStack(spacing: 28) {
                metricCell("内存", model.memoryTemp.map(Fmt.temp) ?? "—", model.memoryTemp.map(heatColor) ?? .primary)
                metricCell("硬盘", model.ssdTemp.map(Fmt.temp) ?? "—", .primary)
                metricCell("风扇", model.fans.isEmpty ? "—" : model.fans.map(String.init).joined(separator: " / ") + " RPM", .primary)
            }
            Text("CPU 温度是各核心传感器的平均，最高的是核心 \(model.hottestCore.map { String($0.label.dropFirst(3)) } ?? "—") 号。")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }
}

struct PowerSection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("功率")
                Spacer()
                Text(model.powerFresh ? "● 守护进程运行中" : "○ 守护进程未运行，请在主窗口里安装")
                    .font(.caption)
                    .foregroundColor(model.powerFresh ? .green : .secondary)
            }
            HStack(spacing: 28) {
                metricCell("CPU", model.cpuMW.map(Fmt.watts) ?? "—", .orange)
                metricCell("GPU", model.gpuMW.map(Fmt.watts) ?? "—", .green)
                metricCell("ANE", model.powerFresh ? Fmt.watts(model.power?.aneMW ?? 0) : "—", .purple)
                metricCell("芯片合计", model.chipMW.map(Fmt.watts) ?? "—", .primary)
            }
            HStack(spacing: 28) {
                metricCell("CPU 频率", model.cpuMHz.map(Fmt.freq) ?? "—", .orange)
                metricCell("GPU 频率", model.gpuMHz.map(Fmt.freq) ?? "—", .green)
                metricCell("GPU 活跃", model.powerFresh ? "\(Int((model.power?.gpuActive ?? 0).rounded()))%" : "—", .primary)
            }
            // 芯片合计 + 其他 = 整机
            if model.systemPower != nil {
                HStack(spacing: 28) {
                    metricCell("其他", model.otherPower.map { Fmt.watts(Int($0 * 1000)) } ?? "—", .gray)
                        .help("整机功率减去 CPU、GPU、ANE：内存、硬盘、风扇和芯片其余部分的功耗")
                    metricCell("整机", model.systemPower.map { Fmt.watts(Int($0 * 1000)) } ?? "—", .purple)
                }
            }
            if let clusters = model.power?.clusters, !clusters.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("各核心簇：活跃频率 · 活跃占比").font(.caption2).foregroundColor(.secondary)
                    HStack(spacing: 12) {
                        ForEach(clusters) { cluster in
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(cluster.name) \(Fmt.freq(cluster.mhz))")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                Text("活跃 \(Int(cluster.active.rounded()))%")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            PowerChart(model: model)
                .frame(height: 60)
            HStack {
                Text("热压力：\(model.power?.thermal ?? "—")")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text("最近 2 分钟")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }
}

struct MemorySection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("内存")
                Spacer()
                Text("\(Fmt.bytes(model.mem.used)) / \(Fmt.bytes(model.mem.total))")
                    .font(.caption)
                    .monospacedDigit()
                Text("\(Int((model.mem.usedFraction * 100).rounded()))%")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(Color.blue)
                        .frame(width: max(4, geometry.size.width * model.mem.usedFraction))
                }
            }
            .frame(height: 8)
            HStack(spacing: 14) {
                legend("App 内存", Fmt.bytes(model.mem.appMemory))
                legend("联动", Fmt.bytes(model.mem.wired))
                legend("已压缩", Fmt.bytes(model.mem.compressed))
                legend("缓存", Fmt.bytes(model.mem.cached))
                legend("空闲", Fmt.bytes(model.mem.free))
            }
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
            Divider()
            ReleaseControl(model: model)
        }
    }

    private func legend(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundColor(.secondary)
            Text(value).font(.caption).monospacedDigit()
        }
    }
}

struct NetworkSection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                sectionTitle("网络")
                Spacer()
                Label(Fmt.rate(model.netIn), systemImage: "arrow.down")
                    .font(.caption)
                    .monospacedDigit()
                Label(Fmt.rate(model.netOut), systemImage: "arrow.up")
                    .font(.caption)
                    .monospacedDigit()
            }
            if model.interfaces.isEmpty {
                Text("尚无流量").font(.caption).foregroundColor(.secondary)
            }
            ForEach(model.interfaces.prefix(6)) { item in
                HStack {
                    Text(item.name).font(.caption)
                    Spacer()
                    Text("↓ \(Fmt.rate(item.inRate))").font(.caption).monospacedDigit()
                    Text("↑ \(Fmt.rate(item.outRate))").font(.caption).monospacedDigit()
                        .frame(width: 100, alignment: .leading)
                }
            }
            Text("本次运行累计：↓ \(Fmt.bytes(model.netInTotal))   ↑ \(Fmt.bytes(model.netOutTotal))")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }
}

/// CPU（橙）/ GPU（绿）功率曲线，取最近窗口的最大值作为纵轴上限。
struct PowerChart: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        let cpu = model.window(model.cpuHistory, seconds: 120).map(\.value)
        let gpu = model.window(model.gpuHistory, seconds: 120).map(\.value)
        let maxValue = max(10, cpu.max() ?? 0, gpu.max() ?? 0)
        GeometryReader { geometry in
            ZStack {
                Path { path in
                    path.addLines(points(cpu, in: geometry.size, maxValue: maxValue))
                }
                .stroke(Color.orange, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                Path { path in
                    path.addLines(points(gpu, in: geometry.size, maxValue: maxValue))
                }
                .stroke(Color.green, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
    }

    private func points(_ history: [Double], in size: CGSize, maxValue: Double) -> [CGPoint] {
        guard history.count > 1 else { return [] }
        let step = size.width / CGFloat(history.count - 1)
        return history.enumerated().map { index, value in
            CGPoint(x: CGFloat(index) * step,
                    y: size.height - 1 - CGFloat(value / maxValue) * (size.height - 2))
        }
    }
}

// MARK: - 桌面悬浮窗

/// 只显示"悬浮窗显示"里勾选的指标。
struct HUDView: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var settings: SettingsStore

    private var shown: [Metric] {
        Metric.allCases.filter { Settings.hudEnabled($0) && $0.isAvailable(in: model) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("PowerBar")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                Button { Settings.hud = false } label: {
                    Image(systemName: "xmark").font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .help("关闭悬浮窗")
            }
            if model.stressRunning {
                HStack {
                    Text("烤机")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(Fmt.clock(model.stressElapsed) + (model.stressDuration.map { " / " + Fmt.clock($0) } ?? ""))
                        .font(.system(.callout, design: .rounded).weight(.medium).monospacedDigit())
                        .foregroundColor(.red)
                }
            }
            ForEach(shown) { metric in
                HStack {
                    Text(metric.title).font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Text(metric.value(model))
                        .font(.system(.callout, design: .rounded).weight(.medium).monospacedDigit())
                        .foregroundColor(metric.displayColor(model))
                }
            }
            if Settings.hudChart {
                PowerChart(model: model)
                    .frame(height: 36)
            }
        }
        .padding(12)
        .frame(width: 250)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .help("拖动可移动位置；在面板的“悬浮窗显示”里选择显示哪些项")
    }
}
