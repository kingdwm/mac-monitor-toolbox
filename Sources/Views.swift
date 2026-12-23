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

/// 核心簇的颜色
func clusterColor(_ name: String) -> Color {
    switch name {
    case "P0": return .orange
    case "P1": return .teal
    default: return .pink
    }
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

// MARK: - 动效

/// 点一下才发生的过渡（悬停、按下、切换页面）。系统设了"减弱动态效果"、或者在离屏渲染图片（--render）时不做动画。
/// 注意：不要给每秒都在变的读数加动画——试过数字滚动（contentTransition(.numericText)），面板开着时 CPU 占用
/// 从 3% 涨到 20% 以上，看着还一卡一卡的，用户明确说普通刷新就行。
enum Motion {
    static let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || RenderMode.isActive
    static let ui: Animation? = reduced ? nil : .easeOut(duration: 0.18)
}

/// 读数的文字：每秒直接换成新数字
struct ValueText: View {
    let text: String
    let color: Color
    var font: Font = .system(.title3, design: .rounded).weight(.semibold).monospacedDigit()
    /// 要不要撑满所在的一格（撑满的话左对齐）
    var expands = true

    var body: some View {
        Text(text)
            .font(font)
            .monospacedDigit()
            .foregroundColor(color)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .frame(maxWidth: expands ? .infinity : nil, alignment: .leading)
    }
}

/// 一明一暗的小圆点。用 Core Animation 的循环动画来做：动画在系统的渲染进程里跑，不占主线程。
/// （别用 TimelineView 驱动：那样每一帧都要 SwiftUI 把整个面板重画一遍，实测面板开着时单核 20% 以上。）
/// active 为 false 时是静止的圆点。
struct PulseDot: View {
    let color: Color
    var active = true

    var body: some View {
        if RenderMode.isActive {
            // 离屏渲染画不了 AppKit 视图，这里画一个静止的圆点
            ZStack {
                Circle().fill(color.opacity(0.22)).frame(width: 9, height: 9)
                Circle().fill(color).frame(width: 6, height: 6)
            }
            .frame(width: 14, height: 14)
        } else {
            PulseDotViewRepresentable(color: color, active: active)
                .frame(width: 14, height: 14)
        }
    }
}

private struct PulseDotViewRepresentable: NSViewRepresentable {
    let color: Color
    let active: Bool

    func makeNSView(context: Context) -> PulseDotView {
        PulseDotView()
    }

    func updateNSView(_ view: PulseDotView, context: Context) {
        view.update(color: NSColor(color), active: active)
    }
}

/// 呼吸灯本体：中间一个点轻轻地呼吸，外面一圈慢慢地放大、变淡
private final class PulseDotView: NSView {
    private let halo = CAShapeLayer()
    private let core = CAShapeLayer()
    private var active = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
        wantsLayer = true
        layer = CALayer()
        layer?.addSublayer(halo)
        layer?.addSublayer(core)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        // 两个图层的锚点都要在圆心，缩放动画才是从中心往外扩
        for shape in [halo, core] {
            shape.bounds = bounds
            shape.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        halo.path = CGPath(ellipseIn: CGRect(x: (bounds.width - 9) / 2, y: (bounds.height - 9) / 2, width: 9, height: 9), transform: nil)
        core.path = CGPath(ellipseIn: CGRect(x: (bounds.width - 6) / 2, y: (bounds.height - 6) / 2, width: 6, height: 6), transform: nil)
    }

    func update(color: NSColor, active: Bool) {
        halo.fillColor = color.withAlphaComponent(0.22).cgColor
        core.fillColor = color.cgColor
        guard active != self.active else { return }
        self.active = active
        guard active else {
            halo.removeAllAnimations()
            core.removeAllAnimations()
            return
        }
        let breathe = CABasicAnimation(keyPath: "transform.scale")
        breathe.fromValue = 1
        breathe.toValue = 1.12
        breathe.duration = 0.8
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        core.add(breathe, forKey: "breathe")

        let spread = CABasicAnimation(keyPath: "transform.scale")
        spread.fromValue = 1.1
        spread.toValue = 1.7
        spread.duration = 1.6
        spread.repeatCount = .infinity
        spread.timingFunction = CAMediaTimingFunction(name: .easeOut)
        halo.add(spread, forKey: "spread")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        fade.duration = 1.6
        fade.repeatCount = .infinity
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        halo.add(fade, forKey: "fade")
    }
}

/// 右上角的状态胶囊："实时" / "烤机 0:42" / "守护进程未运行"
struct StatusPill: View {
    let text: String
    let color: Color
    var active = true

    var body: some View {
        HStack(spacing: 5) {
            PulseDot(color: color, active: active)
            Text(text)
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundColor(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.12)))
        .overlay(Capsule().strokeBorder(color.opacity(0.25)))
    }
}

private final class HoverState: ObservableObject {
    @Published var isOn = false
}

/// 悬停时底色变亮、按下时缩一下的按钮
struct SoftButtonStyle: ButtonStyle {
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        SoftButtonBody(configuration: configuration, tint: tint)
    }
}

private struct SoftButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color?
    @StateObject private var hover = HoverState()

    var body: some View {
        let color = tint ?? .primary
        configuration.label
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .foregroundColor(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color.opacity(hover.isOn ? 0.24 : 0.1)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(color.opacity(hover.isOn ? 0.3 : 0.12)))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(Motion.ui, value: hover.isOn)
            .animation(Motion.ui, value: configuration.isPressed)
            .contentShape(Rectangle())
            .onHover { hover.isOn = $0 }
    }
}

/// 分段选择：选中的一格有一个会滑动的底色。自己画而不用系统的分段控件：
/// 一是切换时有动画，二是离屏渲染（--render）时能画出真实的样子（系统控件离屏渲染时只是个占位图）
struct SegmentedTabs<Option: Hashable>: View {
    let options: [Option]
    let title: (Option) -> String
    @Binding var selection: Option
    var enabled = true

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width / CGFloat(max(1, options.count))
            let index = options.firstIndex(of: selection) ?? 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.06))
                GeometryReader { _ in
                    Capsule()
                        .fill(Color.accentColor.opacity(0.16))
                        .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.25)))
                }
                .frame(width: width)
                .offset(x: width * CGFloat(index))
                .animation(Motion.ui, value: selection)
                HStack(spacing: 0) {
                    ForEach(options.indices, id: \.self) { position in
                        Button { selection = options[position] } label: {
                            Text(title(options[position]))
                                .font(.callout.weight(position == index ? .semibold : .regular))
                                .foregroundColor(position == index ? .primary : .secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(height: 24)
        .opacity(enabled ? 1 : 0.4)
        .allowsHitTesting(enabled)
    }
}

// MARK: - 共用控件

/// 一组指标开关，每行三个；extra 是附加在最后的一项（悬浮窗的"功率曲线"、菜单栏的"功率小曲线"）
struct MetricSwitches: View {
    @ObservedObject var settings: SettingsStore
    var title: String? = nil
    var extra: Binding<Bool>? = nil
    var extraTitle = "功率曲线"
    let binding: (Metric) -> Binding<Bool>

    var body: some View {
        let items: [(String, Binding<Bool>)] = Metric.allCases.map { ($0.title, binding($0)) } + (extra.map { [(extraTitle, $0)] } ?? [])
        let rows = stride(from: 0, to: items.count, by: 3).map { start in Array(items[start..<min(start + 3, items.count)]) }
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title).font(.caption).foregroundColor(.secondary)
            }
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
                .buttonStyle(SoftButtonStyle())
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

// MARK: - 面板的显示状态

enum PanelTab: String, CaseIterable, Identifiable {
    case monitor, settings
    var id: String { rawValue }
    var title: String { self == .monitor ? "监控" : "显示设置" }
}

/// 面板的状态：开着没、在哪一页、出场动画走到哪一步。由 StatusBarController 维护，面板里的视图跟着它做动画
final class PanelState: ObservableObject {
    @Published var shown = false
    @Published var tab: PanelTab = .monitor
    /// 出场动画：面板刚打开时各张卡片依次浮出来
    @Published var appeared = true
    /// 换页以后内容高度变了，面板要重新量尺寸
    var onLayoutChange: (() -> Void)?

    func select(_ tab: PanelTab) {
        guard tab != self.tab else { return }
        withAnimation(Motion.ui) { self.tab = tab }
        // 过渡动画期间新旧两页都在，量出来的高度不是最终值，动画结束再量一次
        DispatchQueue.main.async { self.onLayoutChange?() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.onLayoutChange?() }
    }

    /// 面板即将打开：先把卡片藏起来，面板出来以后再让它们依次浮出来
    func prepareToShow() {
        appeared = Motion.reduced
        if !Motion.reduced {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                withAnimation(.easeOut(duration: 0.32)) { self.appeared = true }
            }
        }
    }
}

// MARK: - 菜单栏下拉面板

struct PopoverView: View {
    @ObservedObject var model: MonitorModel
    @ObservedObject var settings: SettingsStore
    @ObservedObject var state: PanelState
    @ObservedObject var updater: Updater
    /// 菜单栏放不下、自动精简了的时候，"显示设置"页顶上有一句提示
    @ObservedObject var statusLayout = StatusBarController.LayoutState.shared
    let onOpenDashboard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            SegmentedTabs(options: PanelTab.allCases, title: \.title,
                          selection: Binding(get: { state.tab }, set: { state.select($0) }))
            // 有新版本、正在更新时多出一行；它出现、消失时面板要重新量高度
            UpdateNotice(updater: updater)
                .onChange(of: updater.phase) { _ in state.onLayoutChange?() }
            ZStack(alignment: .top) {
                switch state.tab {
                case .monitor:
                    monitor
                        .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .leading)),
                                                removal: .opacity.combined(with: .move(edge: .trailing))))
                case .settings:
                    settingsPane
                        .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .trailing)),
                                                removal: .opacity.combined(with: .move(edge: .leading))))
                }
            }
        }
        .padding(12)
        .frame(width: 380)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.horizontal.fill")
                .font(.title3.weight(.semibold))
                .foregroundColor(.orange)
            Text("PowerBar").font(.headline)
            Spacer()
            if model.stressRunning {
                StatusPill(text: "烤机 \(Fmt.clock(model.stressElapsed))", color: .red, active: state.shown)
            } else if model.powerFresh {
                StatusPill(text: "实时", color: .green, active: state.shown)
            } else {
                StatusPill(text: "守护进程未运行", color: .orange, active: false)
            }
        }
    }

    private var monitor: some View {
        VStack(alignment: .leading, spacing: 10) {
            entry(0) {
                PanelCard(icon: "bolt.fill", tint: .orange, title: "功率与频率") {
                    PowerSection(model: model)
                }
            }
            entry(1) {
                PanelCard(icon: "thermometer.medium", tint: .red, title: "温度") {
                    TemperatureSection(model: model)
                }
            }
            entry(2) {
                PanelCard(icon: "memorychip", tint: .blue, title: "内存") {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        ValueText(text: Fmt.bytes(model.mem.used), color: .blue, font: .callout.weight(.semibold), expands: false)
                        Text("\(Int((model.mem.usedFraction * 100).rounded()))%")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                } content: {
                    MemorySection(model: model)
                }
            }
            entry(3) {
                PanelCard(icon: "network", tint: .teal, title: "网络") {
                    NetworkSection(model: model)
                }
            }
            actionBar
        }
    }

    private var settingsPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let note = statusLayout.note {
                StatusFitNote(note: note)
            }
            PanelCard(icon: "menubar.rectangle", tint: .purple, title: "菜单栏显示") {
                MetricSwitches(settings: settings,
                               extra: Binding(get: { Settings.statusSparkline }, set: { Settings.statusSparkline = $0 }),
                               extraTitle: "功率小曲线",
                               binding: MetricBinding.status)
            }
            PanelCard(icon: "rectangle.on.rectangle", tint: .indigo, title: "悬浮窗显示") {
                MetricSwitches(settings: settings,
                               extra: Binding(get: { Settings.hudChart }, set: { Settings.hudChart = $0 }),
                               binding: MetricBinding.hud)
            }
            PanelCard(icon: "gearshape", tint: .gray, title: "其他") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("桌面悬浮窗", isOn: Binding(get: { Settings.hud }, set: { Settings.hud = $0 }))
                        .toggleStyle(.checkbox)
                    Toggle("开机自动启动", isOn: Binding(get: { LaunchAgent.isEnabled }, set: { LaunchAgent.setEnabled($0) }))
                        .toggleStyle(.checkbox)
                    Toggle("自动检查更新", isOn: Binding(get: { Settings.checkUpdates }, set: { Settings.checkUpdates = $0 }))
                        .toggleStyle(.checkbox)
                        .help("启动后和之后每 6 小时问一次 GitHub 上最新的版本号；只发一个普通请求，不带这台机器的任何信息")
                    HStack(spacing: 6) {
                        Image(systemName: "person.crop.circle")
                            .foregroundColor(.secondary)
                        Text("PowerBar \(AppInfo.version) · 开发者 \(AppInfo.author)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button(updater.isChecking ? "正在检查…" : "检查更新") { updater.check(manual: true) }
                            .buttonStyle(SoftButtonStyle())
                            .disabled(updater.isChecking || updater.isBusy)
                    }
                    Text("菜单栏全部关闭时只保留一个小图标。功率小曲线显示菜单栏里功率读数的变化，烤机时图标外圈是进度环。\n已用内存 = App 内存 + 联动 + 已压缩（活动监视器口径）。\n功率和频率来自 powermetrics 守护进程，是芯片的估算值；温度和整机功率来自机器内部的传感器。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        // 顶上那句"放不下"的提示出现、消失时面板要重新量高度
        .onChange(of: statusLayout.note) { _ in state.onLayoutChange?() }
    }

    /// 出场动画：面板刚打开时卡片依次浮出来
    private func entry<Content: View>(_ index: Int, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .opacity(state.appeared ? 1 : 0)
            .offset(y: state.appeared ? 0 : 10)
            .animation(.easeOut(duration: 0.3).delay(Double(index) * 0.045), value: state.appeared)
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            Button("主窗口", action: onOpenDashboard)
                .buttonStyle(SoftButtonStyle())
                .help("打开完整的仪表板窗口")
            Button("活动监视器") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
            .buttonStyle(SoftButtonStyle())
            Spacer(minLength: 4)
            StressButton(model: model, active: state.shown)
                .buttonStyle(SoftButtonStyle(tint: model.stressRunning ? .red : .orange))
            Button("退出") { NSApp.terminate(nil) }
                .buttonStyle(SoftButtonStyle())
                .help("退出 PowerBar")
        }
    }
}

/// 菜单栏放不下、自动精简了时的提示（面板和主窗口的"显示设置"里各一条）
struct StatusFitNote: View {
    let note: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundColor(.orange)
                .padding(.top, 1)
            Text(note + "。想多显示几项，可以少勾几项，或者去掉别的程序的菜单栏图标。")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.10)))
    }
}

/// 一键烤机的按钮：没在烤时点一下开始（按上次选的时长，默认 5 分钟），烤的时候变成"停止"，前面的小红点一明一暗
struct StressButton: View {
    @ObservedObject var model: MonitorModel
    /// 面板没开的时候传 false，呼吸灯不跑定时器
    var active = true

    var body: some View {
        Button {
            if model.stressRunning {
                model.stopStress()
            } else {
                model.startStress(seconds: Settings.stressDuration)
            }
        } label: {
            HStack(spacing: 5) {
                if model.stressRunning {
                    PulseDot(color: .red, active: active)
                        .padding(.leading, -3)
                }
                Text(model.stressRunning ? "停止烤机" : "烤机")
            }
        }
        .help(model.stressRunning ? "停止烤机" : "让 CPU 和 GPU 同时跑满（\(Settings.stressDuration.map { Fmt.duration($0) } ?? "手动停止")），看温度、功率和风扇的表现")
    }
}

/// 面板里的一张卡片：带图标的小标题 + 右上角的附加内容 + 正文
private struct PanelCard<Content: View, Trailing: View>: View {
    let icon: String
    let tint: Color
    let title: String
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    init(icon: String, tint: Color, title: String, @ViewBuilder content: @escaping () -> Content) where Trailing == EmptyView {
        self.icon = icon
        self.tint = tint
        self.title = title
        self.trailing = { EmptyView() }
        self.content = content
    }

    init(icon: String, tint: Color, title: String, @ViewBuilder trailing: @escaping () -> Trailing, @ViewBuilder content: @escaping () -> Content) {
        self.icon = icon
        self.tint = tint
        self.title = title
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(tint)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                trailing()
            }
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}

/// 面板里的一格"标题 + 读数"，三列一排
private struct PanelGrid<Content: View>: View {
    let columns: Int
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), alignment: .leading, spacing: 8) {
            content
        }
    }
}

private let panelValueFont = Font.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit()
/// 一排四格时用的稍小一号的读数
private let panelCompactFont = Font.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit()

/// 面板里的一格"小标题 + 读数"
private struct PanelTile: View {
    let label: String
    let text: String
    let color: Color
    var font = panelValueFont

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
            ValueText(text: text, color: color, font: font)
        }
        .panelTileChrome()
    }
}

/// 温度格：读数下面有一根按冷热变色、按温度长短的小条
private struct TempTile: View {
    let label: String
    let celsius: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
            ValueText(text: celsius.map(Fmt.temp) ?? "—", color: celsius.map(heatColor) ?? .primary, font: panelValueFont)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(celsius.map(heatBarColor) ?? Color.secondary.opacity(0.3))
                        .frame(width: max(3, geometry.size.width * CGFloat(min(1, (celsius ?? 0) / 110))))
                }
            }
            .frame(height: 3)
        }
        .panelTileChrome()
    }
}

/// 下载 / 上传速率的一格，带箭头
private struct RateTile: View {
    let symbol: String
    let label: String
    let rate: Double
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundColor(color)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.caption)
                    .foregroundColor(.secondary)
                ValueText(text: Fmt.rate(rate), color: color, font: panelValueFont, expands: false)
            }
        }
        .panelTileChrome(fill: color.opacity(0.08))
    }
}

private extension View {
    /// 面板里小格子的内边距、底色和圆角
    func panelTileChrome(fill: Color = Color.primary.opacity(0.04)) -> some View {
        self
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(fill))
    }
}

struct TemperatureSection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.sensors.isEmpty {
                Text("读不到温度传感器。温度来自机器内部的传感器，由 App 直接读取，不需要守护进程。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                PanelGrid(columns: 3) {
                    TempTile(label: "CPU", celsius: model.cpuTemp)
                    TempTile(label: "CPU 最高", celsius: model.cpuMaxTemp)
                    TempTile(label: "GPU", celsius: model.gpuTemp)
                    TempTile(label: "内存", celsius: model.memoryTemp)
                    TempTile(label: "硬盘", celsius: model.ssdTemp)
                    PanelTile(label: "风扇", text: model.fans.max().map { "\($0) RPM" } ?? "—", color: .primary)
                        .help(model.fans.isEmpty ? "读不到风扇转速" : "风扇转速：" + model.fans.map(String.init).joined(separator: " / ") + " RPM")
                }
                Text("CPU 温度是各核心的平均，最高的是核心 \(model.hottestCore.map { String($0.label.dropFirst(3)) } ?? "—") 号；70 °C 起偏热，90 °C 起过热。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }
}

struct PowerSection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        let fresh = model.powerFresh
        VStack(alignment: .leading, spacing: 10) {
            // 第一行是芯片里的三块和它们的合计；第二行开头两个是"芯片合计 + 其他功率 = 整机功率"
            PanelGrid(columns: 4) {
                PanelTile(label: "CPU", text: fresh ? Fmt.watts(model.power?.cpuMW ?? 0) : "—", color: .orange, font: panelCompactFont)
                PanelTile(label: "GPU", text: fresh ? Fmt.watts(model.power?.gpuMW ?? 0) : "—", color: .green, font: panelCompactFont)
                PanelTile(label: "ANE", text: fresh ? Fmt.watts(model.power?.aneMW ?? 0) : "—", color: .purple, font: panelCompactFont)
                PanelTile(label: "芯片合计", text: model.chipMW.map(Fmt.watts) ?? "—", color: .primary, font: panelCompactFont)
                    .help("CPU + GPU + ANE 的功耗，也就是芯片这一部分的合计")
                if model.systemPower != nil {
                    PanelTile(label: "其他", text: model.otherPower.map { Fmt.watts(Int($0 * 1000)) } ?? "—", color: .gray, font: panelCompactFont)
                        .help("整机功率减去 CPU、GPU、ANE：内存、硬盘、风扇和芯片其余部分的功耗")
                    PanelTile(label: "整机", text: model.systemPower.map { Fmt.watts(Int($0 * 1000)) } ?? "—", color: .purple, font: panelCompactFont)
                }
                PanelTile(label: "CPU 频率", text: model.cpuMHz.map(Fmt.freq) ?? "—", color: .orange, font: panelCompactFont)
                PanelTile(label: "GPU 频率", text: model.gpuMHz.map(Fmt.freq) ?? "—", color: .green, font: panelCompactFont)
            }
            clusters
            PowerChart(model: model, showsGrid: true)
                .frame(height: 54)
            HStack {
                Text("热压力：\(model.power?.thermal ?? "—")")
                Text("GPU 活跃 " + (fresh ? "\(Int((model.power?.gpuActive ?? 0).rounded()))%" : "—"))
                    .monospacedDigit()
                Spacer()
                Text("最近 2 分钟")
                    .font(.caption2)
            }
            .font(.caption)
            .foregroundColor(.secondary)
        }
    }

    /// 各核心簇：活跃频率，下面一根小条是活跃占比
    @ViewBuilder private var clusters: some View {
        if let clusters = model.power?.clusters, !clusters.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text("各核心簇：活跃频率 · 活跃占比").font(.caption2).foregroundColor(.secondary)
                HStack(spacing: 10) {
                    ForEach(clusters) { cluster in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Circle().fill(clusterColor(cluster.name)).frame(width: 6, height: 6)
                                Text("\(cluster.name) \(Fmt.freq(cluster.mhz))")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.08))
                                    Capsule()
                                        .fill(clusterColor(cluster.name))
                                        .frame(width: max(2, geometry.size.width * CGFloat(min(1, cluster.active / 100))))
                                }
                            }
                            .frame(height: 3)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help("\(cluster.name) 簇：活跃频率 \(Fmt.freq(cluster.mhz))，活跃时间占比 \(Int(cluster.active.rounded()))%")
                    }
                }
            }
        }
    }
}

struct MemorySection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // 已用的部分是蓝色，上面一半浅一点，看着有点立体感
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    Capsule()
                        .fill(LinearGradient(colors: [.blue.opacity(0.65), .blue], startPoint: .top, endPoint: .bottom))
                        .frame(width: max(6, geometry.size.width * CGFloat(model.mem.usedFraction)))
                }
            }
            .frame(height: 10)
            HStack(spacing: 10) {
                legend("App 内存", model.mem.appMemory, .blue)
                legend("联动", model.mem.wired, .indigo)
                legend("已压缩", model.mem.compressed, .purple)
                legend("缓存", model.mem.cached, .teal)
                legend("空闲", model.mem.free, Color(nsColor: .systemGray))
            }
            HStack {
                if model.mem.swapUsed > 0 {
                    Text("交换空间：\(Fmt.bytes(model.mem.swapUsed)) / \(Fmt.bytes(model.mem.swapTotal))")
                }
                Spacer()
                Text("内存压力：\(model.mem.pressureName)")
                    .foregroundColor(model.mem.pressureLevel == 1 ? .secondary : .orange)
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(.secondary)
            ReleaseControl(model: model)
        }
    }

    private func legend(_ label: String, _ value: UInt64, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) {
                Circle().fill(color).frame(width: 5, height: 5)
                Text(label).font(.caption2).foregroundColor(.secondary)
            }
            Text(Fmt.bytes(value)).font(.caption).monospacedDigit()
        }
    }
}

struct NetworkSection: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RateTile(symbol: "arrow.down", label: "下载", rate: model.netIn, color: .teal)
                RateTile(symbol: "arrow.up", label: "上传", rate: model.netOut, color: .purple)
            }
            if model.interfaces.isEmpty {
                Text("尚无流量").font(.caption).foregroundColor(.secondary)
            }
            ForEach(model.interfaces.prefix(4)) { item in
                HStack(spacing: 8) {
                    Text(item.name)
                        .font(.caption)
                        .frame(width: 56, alignment: .leading)
                        .lineLimit(1)
                    Text("↓ \(Fmt.rate(item.inRate))").font(.caption).monospacedDigit()
                        .frame(width: 96, alignment: .leading)
                    Text("↑ \(Fmt.rate(item.outRate))").font(.caption).monospacedDigit()
                        .frame(width: 96, alignment: .leading)
                }
            }
            Text("本次运行累计：↓ \(Fmt.bytes(model.netInTotal))   ↑ \(Fmt.bytes(model.netOutTotal))")
                .font(.caption2)
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
    }
}

/// CPU（橙）/ GPU（绿）功率曲线，取最近窗口的最大值作为纵轴上限。线下面铺一层渐变，末端有一个发亮的点。
struct PowerChart: View {
    @ObservedObject var model: MonitorModel
    var seconds = 120
    /// 画几条淡淡的横线做刻度
    var showsGrid = false

    var body: some View {
        let cpu = model.window(model.cpuHistory, seconds: seconds).map(\.value)
        let gpu = model.window(model.gpuHistory, seconds: seconds).map(\.value)
        let maxValue = max(10, cpu.max() ?? 0, gpu.max() ?? 0)
        Canvas { context, size in
            if showsGrid {
                var grid = Path()
                for fraction in [0.25, 0.5, 0.75] {
                    let y = (size.height * fraction).rounded() + 0.5
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(Color.primary.opacity(0.07)), lineWidth: 1)
            }
            func position(_ index: Int, _ count: Int, _ value: Double) -> CGPoint {
                CGPoint(x: count > 1 ? size.width * CGFloat(index) / CGFloat(count - 1) : size.width,
                        y: size.height - 1.5 - CGFloat(value / maxValue) * (size.height - 3))
            }
            for (values, color) in [(cpu, Color.orange), (gpu, Color.green)] where !values.isEmpty {
                var line = Path()
                line.addLines(values.enumerated().map { position($0.offset, values.count, $0.element) })
                // 曲线下面的渐变
                var area = line
                area.addLine(to: CGPoint(x: size.width, y: size.height))
                area.addLine(to: CGPoint(x: 0, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.26), color.opacity(0)]),
                                                         startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                // 末端发亮的小点
                if let last = values.last {
                    var glow = context
                    glow.addFilter(.shadow(color: color.opacity(0.9), radius: 3, x: 0, y: 0))
                    let end = position(values.count - 1, values.count, last)
                    glow.fill(Path(ellipseIn: CGRect(x: end.x - 2, y: end.y - 2, width: 4, height: 4)), with: .color(color))
                }
            }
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
                HStack(spacing: 5) {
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
