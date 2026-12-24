import AppKit
import Combine
import SwiftUI

/// 用户设置，存 UserDefaults。
enum Settings {
    private static let defaults = UserDefaults.standard

    private static func bool(_ key: String, default defaultValue: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? defaultValue : defaults.bool(forKey: key)
    }

    /// 菜单栏里是否显示某一项；v0.1 的旧键（pb.showCPU 等）存在时沿用其值
    static func statusEnabled(_ metric: Metric) -> Bool {
        if defaults.object(forKey: metric.statusKey) == nil,
           let legacyKey = metric.legacyStatusKey,
           defaults.object(forKey: legacyKey) != nil {
            return defaults.bool(forKey: legacyKey)
        }
        return bool(metric.statusKey, default: true)
    }

    static func setStatus(_ metric: Metric, _ enabled: Bool) {
        defaults.set(enabled, forKey: metric.statusKey)
    }

    /// 菜单栏末尾的功率小曲线
    static var statusSparkline: Bool {
        get { bool("pb.status.sparkline", default: true) }
        set { defaults.set(newValue, forKey: "pb.status.sparkline") }
    }

    static func hudEnabled(_ metric: Metric) -> Bool {
        bool(metric.hudKey, default: true)
    }

    static func setHUD(_ metric: Metric, _ enabled: Bool) {
        defaults.set(enabled, forKey: metric.hudKey)
    }

    static var hudChart: Bool {
        get { bool("pb.hud.chart", default: true) }
        set { defaults.set(newValue, forKey: "pb.hud.chart") }
    }

    static var hud: Bool {
        get { bool("pb.hud", default: false) }
        set { defaults.set(newValue, forKey: "pb.hud") }
    }

    /// "释放内存"时是否用短暂申请内存的方式促使系统压缩闲置内存
    static var releaseCompact: Bool {
        get { bool("pb.release.compact", default: true) }
        set { defaults.set(newValue, forKey: "pb.release.compact") }
    }

    /// 启动后和之后每隔几小时问一次 GitHub 上有没有新版本
    static var checkUpdates: Bool {
        get { bool("pb.update.check", default: true) }
        set { defaults.set(newValue, forKey: "pb.update.check") }
    }

    /// 是否作为普通 App 显示在程序坞（关掉就只剩菜单栏图标）
    static var dockIcon: Bool {
        get { bool("pb.dockIcon", default: true) }
        set {
            defaults.set(newValue, forKey: "pb.dockIcon")
            NSApp.setActivationPolicy(newValue ? .regular : .accessory)
        }
    }

    static let hudFrameKey = "pb.hudFrame"

    /// 烤机时长，单位秒；0 表示一直跑到手动停止。面板、右键菜单和主窗口共用这一个设置
    static var stressSeconds: TimeInterval {
        get { defaults.object(forKey: "pb.stress.seconds") == nil ? 300 : defaults.double(forKey: "pb.stress.seconds") }
        set { defaults.set(newValue, forKey: "pb.stress.seconds") }
    }

    /// 同上，0 换成 nil（手动停止）
    static var stressDuration: TimeInterval? {
        let seconds = stressSeconds
        return seconds > 0 ? seconds : nil
    }
}

/// 菜单栏、下拉面板、主窗口、桌面悬浮窗和右键菜单。
final class StatusBarController: NSObject, NSPopoverDelegate, NSMenuDelegate {
    /// 更新模块打开主窗口、把前台还给别的程序时要找到这里
    weak static var shared: StatusBarController?

    /// 菜单栏项此刻的精简情况，面板和主窗口的"显示设置"里显示一句提示
    final class LayoutState: ObservableObject {
        static let shared = LayoutState()
        /// 放不下、自动精简了时的说明；完整显示时为 nil
        @Published var note: String?
    }

    private let model: MonitorModel
    private let settings = SettingsStore()
    private let statusItem: NSStatusItem
    private let canvas = StatusBarCanvas()
    private let popover = NSPopover()
    /// 面板的状态（开着没、在哪一页、出场动画）；面板里的视图跟着它做动画
    private let panelState = PanelState()
    private var dashboard: DashboardController?
    private var hud: NSPanel?
    private var cancellables = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    /// 打开面板、右键菜单或主窗口之前，前台是哪个 App；关掉之后把前台还给它
    var appToRestore: NSRunningApplication?
    /// 正在显示的右键菜单（显示期间要留着它，才能在它关闭时做收尾）
    private var contextMenu: NSMenu?
    /// 图标颜色跟着变的"负载"：芯片功率的指数移动平均，单位 W
    private var smoothedLoad: Double?

    // MARK: 放不下时自动精简
    //
    // 菜单栏放不下的状态栏项，系统不裁剪也不报错，而是把它的窗口整个挪到屏幕下方外面，看上去就是"没有了"。
    // 带刘海的 MacBook 上，菜单栏右侧能放第三方图标的地方只有三四百点，而完整的一串读数有五六百点。
    // 所以这里按档精简：0 完整；1 去掉功率小曲线；2 去掉各格的标签、只留读数；3 起从最后一项开始逐个收起；
    // 全部收起了就只剩图标。发现被挪出去了就再收一档，直到放得下。
    private(set) var level = 0
    /// 各个前台程序下，确认放得下的最宽一档（菜单短的程序放得下更宽的）；切回那个程序时放开回去
    private var fittingLevel: [String: Int] = [:]
    private var adaptTimer: Timer?
    /// 菜单栏显示哪些项的记号：变了才从头试完整的样子
    private var statusSignature = StatusBarController.signature()
    /// 调试：POWERBAR_STATUS_EXTRA_LENGTH 给每一档都加上这么多宽度，用来在屏幕宽的机器上试"放不下"
    private static let extraLength = ProcessInfo.processInfo.environment["POWERBAR_STATUS_EXTRA_LENGTH"].flatMap { Double($0) } ?? 0

    init(model: MonitorModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        Self.shared = self

        statusItem.autosaveName = "com.damowangking.powerbar"
        // 挂上自绘视图以后 statusItem.button 就是 nil 了，点击由视图自己转过来
        statusItem.view = canvas
        canvas.onClick = { [weak self] in self?.statusItemClicked() }
        canvas.onRightClick = { [weak self] in self?.showContextMenu() }

        // 面板里的界面不在这里建：每次打开时现建，关掉就拆（见 showPopover 和 popoverDidClose）
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        panelState.onLayoutChange = { [weak self] in self?.fitPopover() }

        model.objectWillChange
            .sink { [weak self] _ in self?.scheduleRender() }
            .store(in: &cancellables)
        ThemeStore.shared.objectWillChange
            .sink { [weak self] _ in self?.scheduleRender() }
            .store(in: &cancellables)
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            // 菜单栏显示哪些项变了：清空各应用记忆档位，从头试一遍完整的样子，放不下会在接下来的一两秒里自动再收
            let currentSignature = Self.signature()
            if statusSignature != currentSignature {
                statusSignature = currentSignature
                fittingLevel.removeAll()
                setLevel(0)
            }
            // 这里不直接重画：重画时可能要往设置里记东西，那会再发一次这个通知；挪到下一轮 run loop 再画就不会套在一起
            scheduleRender()
            syncHUD()
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let moved = note.object as? NSWindow else { return }
            if moved === hud {
                scheduleHUDFrameSave()
            } else if moved === canvas.window {
                // 系统挪动了菜单栏项（放不下了，或者又放得下了），马上看一眼
                scheduleAdapt()
            }
        })
        // 换了分辨率、插拔显示器、菜单栏挪到别的屏幕：能放多宽变了，清空记忆并从头试
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.fittingLevel.removeAll()
            self?.setLevel(0)
            self?.scheduleAdapt()
        })
        // 切到别的程序时菜单的长短变了：注意此通知由 NSWorkspace.shared.notificationCenter 发出，而非 NotificationCenter.default
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            if let remembered = fittingLevel[app.bundleIdentifier ?? ""], remembered < level {
                setLevel(remembered)
            }
            scheduleAdapt()
        })

        render()
        syncHUD()
    }

    deinit {
        adaptTimer?.invalidate()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    // MARK: - 主窗口

    var dashboardVisible: Bool { dashboard?.isVisible ?? false }
    /// 主窗口是不是当前窗口；AppDelegate 用它决定 ⌘Q、⌘H 要不要响应
    var dashboardIsKey: Bool { dashboard?.isKey ?? false }

    /// 调试用：渲染模式下不显示菜单栏项，免得和正式运行的实例重复
    func hideStatusBarItem() {
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    func showDashboard() {
        if dashboard == nil {
            dashboard = DashboardController(model: model, settings: settings)
        }
        // 窗口关闭时把前台还给它打开之前的 App；面板随后自己关掉时就不要再还了，不然会把刚打开的窗口挤到后面
        dashboard?.appToRestore = appToRestore
        appToRestore = nil
        dashboard?.show()
    }

    /// 调试用：`--window-shot` 把主窗口按真实样子画成图片（见 DashboardController.windowShot）
    func dashboardWindowShot(to path: String) {
        if dashboard == nil {
            dashboard = DashboardController(model: model, settings: settings)
        }
        Task { @MainActor in dashboard?.windowShot(to: path) }
    }

    func toggleDashboard() {
        if dashboard == nil {
            dashboard = DashboardController(model: model, settings: settings)
        }
        dashboard?.appToRestore = appToRestore
        appToRestore = nil
        dashboard?.toggle()
    }

    // MARK: - 菜单栏

    /// 模型每秒变十几次，每次都会通知过来；合并到下一轮主线程循环只重画一次
    private var renderScheduled = false

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        // 挂在 run loop 的 common 模式上，而不是主队列：右键菜单开着的时候主队列的块不跑，
        // 这样写菜单开着时状态栏照样每秒刷新
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            guard let self else { return }
            self.renderScheduled = false
            self.render()
            self.fitHUD()
        }
    }

    /// 菜单栏这一刻要显示的内容。level 是精简的档次，见类开头"放不下时自动精简"的说明
    private func content(level: Int) -> StatusBarContent {
        let shown = enabledMetrics
        // 3 档起从最后一项开始收起（网络的优先级最低，往前依次是内存、整机、硬盘温度…，功率留到最后）
        let parts = shown.dropLast(max(0, level - 2)).map { statusPart(for: $0) }
        // 功率小曲线：只在完整的那一档、开着这个开关、并且菜单栏里显示了功率读数时才画
        let showsSparkline = level == 0 && Settings.statusSparkline && parts.contains { $0.group == .power }
        var sparkline: [SparkPoint] = []
        if showsSparkline, model.powerFresh {
            let cpu = model.cpuHistory.suffix(StatusBarCanvas.sparkSeconds)
            let gpu = model.gpuHistory.suffix(StatusBarCanvas.sparkSeconds)
            sparkline = zip(cpu, gpu).map { SparkPoint(cpu: $0.value, gpu: $1.value) }
        }
        // 图标颜色跟着芯片负载走；取移动平均，颜色不会一秒一跳
        if model.powerFresh, let load = model.chipMW.map({ Double($0) }) {
            smoothedLoad = smoothedLoad.map { $0 + (load / 1000 - $0) * 0.3 } ?? load / 1000
        }
        let stress: StressBadge? = model.stressRunning
            ? StressBadge(progress: model.stressDuration.map { min(1, model.stressElapsed / $0) }, text: Fmt.clock(model.stressElapsed))
            : nil
        let summary = parts.map { "\($0.label) \($0.value)" }.joined(separator: "，")
        let theme = ThemeStore.shared
        return StatusBarContent(parts: parts, iconSymbol: theme.statusIcon.symbolName, prefix: theme.statusPrefix,
                                iconColor: Self.loadColor(smoothedLoad, fresh: model.powerFresh), sparkline: sparkline,
                                showsSparkline: showsSparkline, showsLabels: level < 2 && !theme.statusForceCompact, stress: stress,
                                summary: summary.isEmpty ? "PowerBar" : summary)
    }

    /// 设置里打开的、这台机器上读得到的指标，按显示顺序
    private var enabledMetrics: [Metric] {
        Metric.allCases.filter { Settings.statusEnabled($0) && $0.isAvailable(in: model) }
    }

    /// 最精简的一档：读数全部收起，只剩图标
    private var maxLevel: Int { 2 + enabledMetrics.count }

    /// 用户在系统设置（控制中心 → 菜单栏）里把这个菜单栏项设成了隐藏、或者按住 ⌘ 把它拖出了菜单栏时，
    /// 系统会在 PowerBar 的设置里记下这一条。macOS 27 用的键名是 NSStatusItem VisibleCC …，更早的系统是 NSStatusItem Visible …
    static let hiddenByUserKeys = ["NSStatusItem VisibleCC com.damowangking.powerbar", "NSStatusItem Visible com.damowangking.powerbar"]

    static var hiddenByUser: Bool {
        hiddenByUserKeys.contains { (UserDefaults.standard.object(forKey: $0) as? Bool) == false }
    }

    /// 菜单栏显示哪些项的记号（外加图标/前缀/紧凑模式与隐藏状态）
    private static func signature() -> String {
        let theme = ThemeStore.shared
        return Metric.allCases.map { Settings.statusEnabled($0) ? "1" : "0" }.joined()
            + (Settings.statusSparkline ? "s" : "-")
            + (hiddenByUser ? "h" : "v")
            + (theme.statusForceCompact ? "c" : "f")
            + "|\(theme.statusIcon.rawValue)|\(theme.statusPrefix)"
    }

    /// 这一档的说明；完整显示时为 nil
    private func levelNote() -> String? {
        let total = enabledMetrics.count
        switch level {
        case 0: return nil
        case 1: return "菜单栏放不下，已去掉功率小曲线"
        case 2: return "菜单栏放不下，已去掉各格的标签，只留读数"
        case let n where n >= 2 + total: return "菜单栏放不下，只剩一个图标；读数点开面板看"
        default: return "菜单栏放不下，已去掉标签，只显示前 \(total - (level - 2)) 项读数"
        }
    }

    private func render() {
        if canvas.update(content(level: level)) {
            canvas.setFrameSize(NSSize(width: canvas.width, height: StatusBarCanvas.height))
        }
        let length = canvas.width + Self.extraLength
        if statusItem.length != length { statusItem.length = length }
        // 正在等系统重新排菜单栏的时候不检查，排完定时器会再看
        if adaptTimer == nil { adapt() }
    }

    /// 换一档
    private func setLevel(_ newLevel: Int) {
        let clamped = min(max(0, newLevel), maxLevel)
        guard clamped != level else { return }
        level = clamped
        render()
        LayoutState.shared.note = levelNote()
    }

    /// 被挪到屏幕外了就再收一档；放得下就记下这个前台程序下能放到哪一档。
    ///
    /// 放不下的样子是系统把菜单栏项的窗口整个挪到屏幕下方外面（macOS 27 上实测：纵坐标变成 −30，高度还是 30）。
    /// 被用户设成隐藏时窗口是 {{0, 0}, {52, 0}}（高度 0），靠高度区分开，那种情况不算放不下。
    /// "自动隐藏菜单栏"是把菜单栏挪到屏幕上方，方向相反，不会当成放不下（这一条没有实测过）。
    /// 系统给的 statusItem.isVisible 和 window.isVisible 这时都还是 1，不能用
    private func adapt() {
        // 优先取状态栏窗口所在的屏幕，防止上下排列多显示器时误拿焦点窗口的 NSScreen.main 误判越界
        guard let window = canvas.window, let screen = window.screen ?? NSScreen.main else { return }
        if window.frame.height >= 20, window.frame.maxY <= screen.frame.minY {
            if level < maxLevel {
                // 先把定时器挂上再换档：换档会重画，重画时这里会被再调一次，排完之前不能连着换
                scheduleAdapt()
                setLevel(level + 1)
            }
            return
        }
        // PowerBar 自己在前台时菜单最短，这时放得下不代表在别的程序下也放得下
        guard !NSApp.isActive else { return }
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        fittingLevel[app] = max(fittingLevel[app] ?? 0, level)
        // 记下现在放到哪一档、多宽，给 --doctor 看（离屏渲染时不写）。刚启动那一两秒读数还是 --，会比较窄，所以宽度差得多时也重写一次。
        // 注意：写设置会同步触发 UserDefaults.didChangeNotification，那里要是直接重画就会套进来再写一次，没完没了地递归。
        // 所以那个通知里只安排下一轮重画；这里也只在值真的变了时才写
        guard !RenderMode.isActive, !isPersistingLevel else { return }
        let defaults = UserDefaults.standard
        let storedLevel = defaults.object(forKey: "pb.status.level") as? Int
        let storedWidth = defaults.object(forKey: "pb.status.width") as? Int ?? 0
        let width = Int(canvas.width)
        guard storedLevel != level || abs(storedWidth - width) > 40 else { return }
        isPersistingLevel = true
        defer { isPersistingLevel = false }
        if storedLevel != level { defaults.set(level, forKey: "pb.status.level") }
        if abs(storedWidth - width) > 40 { defaults.set(width, forKey: "pb.status.width") }
    }

    /// 正在往设置里记档位（防止被通知回调套进来重复写）
    private var isPersistingLevel = false

    /// 等一小会儿再检查：改了宽度以后系统要过一轮才把菜单栏重新排好
    private func scheduleAdapt() {
        guard adaptTimer == nil else { return }
        let timer = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let self else { return }
            adaptTimer = nil
            render()
        }
        RunLoop.main.add(timer, forMode: .common)
        adaptTimer = timer
    }

    /// 调试：菜单栏项此刻的状态——放得下和放不下时各是什么样（POWERBAR_SELFTEST=status 每秒调一次）
    func printStatusBarState(tick: Int) {
        let window = canvas.window
        let screen = NSScreen.main
        let parked = window != nil && screen != nil && window!.frame.height >= 20 && window!.frame.maxY <= screen!.frame.minY
        var lines = ["[\(tick)] 第 \(level) 档（最多到 \(maxLevel)），内容宽 \(Int(canvas.width))，statusItem.length \(statusItem.length)，"
                     + (StatusBarController.hiddenByUser ? "被设成了隐藏" : parked ? "放不下：被挪到屏幕外了" : "在屏幕上")]
        lines.append("  canvas frame=\(NSStringFromRect(canvas.frame)) hidden=\(canvas.isHiddenOrHasHiddenAncestor)")
        if let window {
            lines.append("  window frame=\(NSStringFromRect(window.frame)) visible=\(window.isVisible) occlusion=\(window.occlusionState.rawValue)")
        } else {
            lines.append("  canvas.window = nil")
        }
        if let screen = window?.screen ?? NSScreen.main {
            let insets = screen.safeAreaInsets
            lines.append("  screen frame=\(NSStringFromRect(screen.frame)) safeArea 左\(insets.left) 右\(insets.right) 上\(insets.top) 下\(insets.bottom)")
        }
        // 菜单栏那一层里别的程序的窗口：看系统自己的菜单栏项占了多宽
        var others: [String] = []
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer >= 24,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? CGFloat, let y = bounds["Y"] as? CGFloat,
                  let width = bounds["Width"] as? CGFloat, let height = bounds["Height"] as? CGFloat, height < 60, width < 700 else { continue }
            let owner = info[kCGWindowOwnerName as String] as? String ?? "?"
            others.append("\(owner) \(Int(width))×\(Int(height))@\(Int(x)),\(Int(y))")
        }
        lines.append("  前台=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?") 记得放得下的档次=\(fittingLevel)")
        lines.append("  菜单栏层里的窗口（\(others.count) 个）：\(others.joined(separator: "；"))")
        FileHandle.standardError.write((lines.joined(separator: "\n") + "\n").data(using: .utf8)!)
    }

    /// 按芯片功耗给图标上色：轻载是绿色，越跑越热越往黄、橙、红走
    private static func loadColor(_ watts: Double?, fresh: Bool) -> NSColor {
        guard fresh, let watts else { return .tertiaryLabelColor }
        let ratio = min(1, max(0, watts / 120))
        let stops: [(Double, NSColor)] = [(0, .systemGreen), (0.35, .systemYellow), (0.7, .systemOrange), (1, .systemRed)]
        for (from, to) in zip(stops, stops.dropFirst()) where ratio <= to.0 {
            return blend(from.1, to.1, (ratio - from.0) / (to.0 - from.0))
        }
        return .systemRed
    }

    private static func blend(_ from: NSColor, _ to: NSColor, _ t: Double) -> NSColor {
        guard let a = from.usingColorSpace(.sRGB), let b = to.usingColorSpace(.sRGB) else { return to }
        return NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                       green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                       blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t, alpha: 1)
    }

    private func statusPart(for metric: Metric) -> StatusPart {
        let missing = "--"
        switch metric {
        case .cpuPower:
            return StatusPart(label: "CPU", value: model.cpuMW.map(Fmt.wattsShort) ?? missing, color: .systemOrange, group: .power)
        case .gpuPower:
            return StatusPart(label: "GPU", value: model.gpuMW.map(Fmt.wattsShort) ?? missing, color: .systemGreen, group: .power)
        case .cpuFreq:
            return StatusPart(label: "CPU", value: model.cpuMHz.map(Fmt.freqShort) ?? missing, color: .systemOrange, group: .frequency)
        case .gpuFreq:
            return StatusPart(label: "GPU", value: model.gpuMHz.map(Fmt.freqShort) ?? missing, color: .systemGreen, group: .frequency)
        case .cpuTemp:
            return StatusPart(label: "CPU", value: model.cpuTemp.map(Fmt.tempShort) ?? missing, color: heatNSColor(model.cpuTemp), group: .temperature)
        case .gpuTemp:
            return StatusPart(label: "GPU", value: model.gpuTemp.map(Fmt.tempShort) ?? missing, color: heatNSColor(model.gpuTemp), group: .temperature)
        case .ssdTemp:
            return StatusPart(label: "硬盘", value: model.ssdTemp.map(Fmt.tempShort) ?? missing, color: .labelColor, group: .temperature)
        case .systemPower:
            return StatusPart(label: "整机", value: model.systemPower.map { Fmt.wattsShort(Int(($0 * 1000).rounded())) } ?? missing,
                              color: .systemPurple, group: .system)
        case .chargePower:
            guard let batt = model.battery else {
                return StatusPart(label: "充电", value: missing, color: .secondaryLabelColor, group: .battery)
            }
            let text: String
            if batt.isExternalConnected {
                text = batt.inputPower.map { Fmt.wattsShort(Int(($0 * 1000).rounded())) } ?? missing
            } else {
                text = batt.batteryPower.map(Fmt.signedWattsShort) ?? missing
            }
            return StatusPart(label: batt.menuBarLabel, value: text, color: chargeNSColor(batt), group: .battery)
        case .memory:
            return StatusPart(label: "内存", value: Fmt.bytesShort(model.mem.used), color: .systemBlue, group: .memory)
        case .network:
            return StatusPart(label: "网络", value: "↓" + Fmt.rateShort(model.netIn) + " ↑" + Fmt.rateShort(model.netOut), color: .labelColor, group: .network)
        }
    }

    private func chargeNSColor(_ batt: BatteryInfo) -> NSColor {
        if batt.isCharging { return .systemGreen }
        if batt.isExternalConnected { return .systemTeal }
        return batt.percentage <= 15 ? .systemRed : .systemOrange
    }

    /// 菜单栏里温度文字的颜色：正常黑、偏热橙、过热红；读不到时是浅灰
    private func heatNSColor(_ celsius: Double?) -> NSColor {
        guard let celsius else { return .secondaryLabelColor }
        switch Fmt.heat(celsius) {
        case .normal: return .labelColor
        case .warm: return .systemOrange
        case .critical: return .systemRed
        }
    }

    // MARK: - 点击

    private func statusItemClicked() {
        if closePending {
            // 手快，关到一半又点了一下。这时候直接叫它打开，系统会先把关闭走完，关闭通知回来时面板的状态就被弄乱了
            // （面板开着，菜单栏却不高亮，里面的实时读数也停了）。所以先记下来，等关闭通知来了再打开
            reopenRequested = true
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        // 同上：正在关的时候不在这里打开，由 popoverDidClose 接手
        if closePending {
            reopenRequested = true
            return
        }
        rememberFrontmostApp()
        model.beginDetailObservation()
        // 界面每次打开时现建。关着的时候要是把它留着，里面的视图照样订阅每秒的读数，
        // 这个看不见的窗口也就跟着每秒重排一遍，CPU 和内存从此回不去（实测关掉面板以后 CPU 从 0.75% 涨到 2.7%，内存从 21 MB 到 240 MB）
        if popover.contentViewController == nil {
            popover.contentViewController = NSHostingController(rootView: PopoverView(model: model, settings: settings, state: panelState,
                                                                                       updater: .shared, theme: .shared) { [weak self] in
                self?.showDashboard()
            })
        }
        fitPopover(force: true)
        canvas.highlighted = true
        panelState.prepareToShow()
        panelState.shown = true
        // 调试（POWERBAR_SELFTEST=popover-cycle）：不做出场动画，打开以后窗口是透明的，见下面
        let animate = popover.animates
        if debugHiddenPopover { popover.animates = false }
        popover.show(relativeTo: canvas.bounds, of: canvas, preferredEdge: .minY)
        popover.animates = animate
        if debugHiddenPopover, let window = popover.contentViewController?.view.window {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
        } else {
            popover.contentViewController?.view.window?.becomeKey()
        }
    }

    /// 面板开始关了（点菜单栏、点面板外面都会走到这里），关闭通知还没来。这中间有半秒多的动画
    private var closePending = false
    /// 关的过程里又被点了菜单栏：关完这一下接着打开
    private var reopenRequested = false

    func popoverWillClose(_ notification: Notification) {
        closePending = true
    }

    func popoverDidClose(_ notification: Notification) {
        debugCloseCount += 1
        closePending = false
        canvas.highlighted = false
        panelState.shown = false
        model.endDetailObservation()
        restoreActivation()
        if let started = debugCloseStarted { debugCloseLatency = CACurrentMediaTime() - started }
        // 把界面拆掉，里面的视图才不再跟着每秒的读数重排。这个通知是关闭动画放完以后才来的（实测晚半秒多），
        // 再挪到下一轮 run loop，别在关闭的收尾过程中动它
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.popover.contentViewController = nil
        }
        // 关到一半又点了菜单栏的：现在关完了，接着打开（排在上面拆界面那一步之后）
        if reopenRequested {
            reopenRequested = false
            DispatchQueue.main.async { [weak self] in self?.showPopover() }
        }
    }

    /// 调试（POWERBAR_SELFTEST=popover-cycle）：面板打开以后透明、不接收鼠标事件，屏幕上看不见它
    private var debugHiddenPopover = false
    /// 调试：调试程序什么时候开始关面板、隔了多久才收到关闭通知、收到了几个
    private var debugCloseStarted: TimeInterval?
    private var debugCloseLatency: TimeInterval?
    private var debugCloseCount = 0

    /// 按内容重新量面板的尺寸。force 时面板还没打开也要量
    private func fitPopover(force: Bool = false) {
        guard force || popover.isShown, let view = popover.contentViewController?.view else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        guard abs(size.height - popover.contentSize.height) > 0.5 || abs(size.width - popover.contentSize.width) > 0.5 else { return }
        popover.contentSize = size
    }

    private func showContextMenu() {
        let menu = NSMenu()
        menu.delegate = self
        // 顶上一栏是实时读数，菜单开着的时候每秒刷新
        let header = NSMenuItem()
        header.view = MenuHeaderView(model: model)
        menu.addItem(header)
        menu.addItem(.separator())
        func add(_ title: String, _ symbol: String, _ action: Selector, state: NSControl.StateValue = .off) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.image = MainMenu.icon(symbol)
            item.state = state
        }
        add("主窗口", "macwindow", #selector(toggleDashboardAction), state: dashboardVisible ? .on : .off)
        add("桌面悬浮窗", "rectangle.on.rectangle", #selector(toggleHUD), state: Settings.hud ? .on : .off)
        add("开机自动启动", "power", #selector(toggleLaunchAtLogin), state: LaunchAgent.isEnabled ? .on : .off)
        menu.addItem(.separator())
        add("释放内存", "memorychip", #selector(releaseMemory))
        add(model.stressRunning ? "停止烤机" : (Settings.stressDuration.map { "烤机 \(Fmt.duration($0))" } ?? "烤机（手动停止）"),
            "flame", #selector(toggleStress), state: model.stressRunning ? .on : .off)
        add("打开活动监视器", "waveform.path.ecg", #selector(openActivityMonitor))
        menu.addItem(.separator())
        // 有新版本时多一项。点了会下载、替换、重启，所以先弹对话框问一句
        let release = Updater.shared.available
        if let release {
            add("有新版本 \(release.tag)…", "sparkles", #selector(installUpdate))
        }
        add(release == nil ? "检查更新…" : "检查更新", "arrow.triangle.2.circlepath", #selector(checkForUpdates))
        add("关于 PowerBar", "info.circle", #selector(showAbout))
        menu.addItem(.separator())
        // 不给这一项加快捷键：菜单开着时按 ⌘Q 多半是想关掉菜单
        add("退出 PowerBar", "xmark.circle", #selector(quit))

        // popUp 会一直卡到菜单关闭为止
        rememberFrontmostApp()
        contextMenu = menu
        lastMenuInfo = "条目 \(menu.items.count) 项，带头部实时读数=\(menu.items.first?.view is MenuHeaderView ? 1 : 0)，带图标=\(menu.items.filter { $0.image != nil }.count)"
        canvas.highlighted = true
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: canvas.bounds.maxY + 6), in: canvas)
        canvas.highlighted = false
        contextMenu = nil
    }

    func menuDidClose(_ menu: NSMenu) {
        (menu.items.first?.view as? MenuHeaderView)?.stop()
        contextMenu = nil
        canvas.highlighted = false
        restoreActivation()
    }

    /// 调试用：上一次右键菜单的样子
    private(set) var lastMenuInfo = "(没弹出过)"

    /// 记下现在的前台 App（不是 PowerBar 自己的话），等面板或菜单关掉后把前台还给它
    private func rememberFrontmostApp() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            appToRestore = front
        }
    }

    /// PowerBar 是带程序坞图标的普通 App，点过面板或菜单以后常常还留在前台：用户接着按 ⌘Q 想退出别的程序，
    /// 退掉的却是 PowerBar，状态栏就这样"过一会没了"。所以面板或菜单一关，就把前台还给之前的 App。
    private func restoreActivation() {
        // PowerBar 本来就不在前台时没什么可还的，记下的那个 App 也别留着，免得下次打开主窗口时把前台还给一个过时的
        guard NSApp.isActive else {
            appToRestore = nil
            return
        }
        guard let app = appToRestore else { return }
        appToRestore = nil
        guard !app.isTerminated else { return }
        Self.yieldActivation(to: app)
    }

    /// PowerBar 在前台时把前台让给另一个 App。macOS 14 起要两步一起做才生效：先声明让出，再请它激活
    static func yieldActivation(to app: NSRunningApplication) {
        if #available(macOS 14.0, *) {
            NSApp.yieldActivation(to: app)
            app.activate()
        } else {
            NSApp.deactivate()
            app.activate(options: [])
        }
    }

    @objc private func toggleDashboardAction() {
        toggleDashboard()
    }

    @objc private func toggleHUD() {
        Settings.hud.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        LaunchAgent.setEnabled(!LaunchAgent.isEnabled)
    }

    @objc private func releaseMemory() {
        model.releaseMemory()
    }

    @objc private func toggleStress() {
        if model.stressRunning {
            model.stopStress()
        } else {
            model.startStress(seconds: Settings.stressDuration)
        }
    }

    @objc private func openActivityMonitor() {
        // 活动监视器打开后自己会到前台，不用再把前台还给之前的 App
        appToRestore = nil
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    @objc private func checkForUpdates() {
        // 查完要弹对话框或者打开主窗口，都是 PowerBar 自己的窗口，前台不用还给别人
        appToRestore = nil
        Updater.shared.check(manual: false, announce: true)
    }

    @objc private func installUpdate() {
        appToRestore = nil
        Updater.shared.downloadAndInstallAskingFirst()
    }

    @objc private func showAbout() {
        // "关于"面板开着的时候 PowerBar 要留在前台，不然面板会被挤到别的窗口后面
        appToRestore = nil
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - 桌面悬浮窗

    /// "设置变了"的通知里会调到它，所以里面不能再同步往设置里写：写会同步再发一次通知，通知又调回它，
    /// 一圈套一圈，一秒钟内栈溢出崩溃（v0.5.7 开发时真崩了才发现）。要写就挪到下一轮 run loop
    private func syncHUD() {
        guard !syncingHUD else { return }
        syncingHUD = true
        defer { syncingHUD = false }
        if Settings.hud {
            if hud == nil { hud = makeHUD() }
            hud?.orderFrontRegardless()
            fitHUD()
        } else if let panel = hud {
            panel.orderOut(nil)
            panel.close()
            hud = nil
            // 拖完马上就关的话，攒着的那次保存要补上，不然最后停的位置没记下来
            if let timer = hudFrameSaveTimer {
                timer.invalidate()
                hudFrameSaveTimer = nil
                let frame = panel.frame
                let key = Settings.hudFrameKey
                DispatchQueue.main.async { UserDefaults.standard.set(NSStringFromRect(frame), forKey: key) }
            }
        }
    }

    private var syncingHUD = false

    /// 拖悬浮窗时系统每挪一下都发一次通知。每一下都往设置里写，会连带触发一串重排、还不停地写磁盘：
    /// 攒着，等半秒没再动才写一次
    private func scheduleHUDFrameSave() {
        hudFrameSaveTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in self?.saveHUDFrameNow() }
        RunLoop.main.add(timer, forMode: .common)
        hudFrameSaveTimer = timer
    }

    private var hudFrameSaveTimer: Timer?

    /// 只从定时器里调（拖动停下半秒以后）：这时写设置不怕套通知
    private func saveHUDFrameNow() {
        hudFrameSaveTimer?.invalidate()
        hudFrameSaveTimer = nil
        guard let panel = hud else { return }
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: Settings.hudFrameKey)
    }

    /// 窗口框至少有一半要落在某块屏幕的可用范围里，才算"在屏幕上"；返回挪回屏幕里的位置，完全在屏幕外时为 nil
    static func keptOnScreen(_ frame: NSRect, visibleFrames: [NSRect]) -> NSRect? {
        for visible in visibleFrames {
            let overlap = frame.intersection(visible)
            guard !overlap.isNull, overlap.width >= frame.width / 2, overlap.height >= frame.height / 2 else { continue }
            var fixed = frame
            fixed.origin.x = min(max(fixed.minX, visible.minX), visible.maxX - fixed.width)
            fixed.origin.y = min(max(fixed.minY, visible.minY), visible.maxY - fixed.height)
            return fixed
        }
        return nil
    }

    /// 调试用：POWERBAR_SELFTEST=hud。按设置里记下的位置造一个悬浮窗，报它实际落在哪；
    /// 再挪两下，看位置是不是等停下来才记、拖完马上关掉时最后的位置有没有记下来
    func debugHUDFrame() {
        let saved = UserDefaults.standard.string(forKey: Settings.hudFrameKey) ?? "(没记过)"
        let key = Settings.hudFrameKey
        // 悬浮窗开关默认是关的：先打开，测完恢复成原来的样子
        let wasOn = Settings.hud
        Settings.hud = true
        syncHUD()
        Self.after(0.6) {
            let frame = self.hud?.frame ?? .zero
            let onScreen = Self.keptOnScreen(frame, visibleFrames: NSScreen.screens.map(\.visibleFrame)) != nil
            FileHandle.standardError.write("hud 记下的位置=\(saved) 实际落在=\(NSStringFromRect(frame)) 在屏幕上=\(onScreen ? 1 : 0) 屏幕=\(NSScreen.screens.map { NSStringFromRect($0.visibleFrame) })\n".data(using: .utf8)!)
            self.hud?.setFrameOrigin(NSPoint(x: frame.minX - 100, y: frame.minY))
            Self.after(0.15) {
                let soon = UserDefaults.standard.string(forKey: key) ?? "(还没记)"
                self.hud?.setFrameOrigin(NSPoint(x: frame.minX - 200, y: frame.minY))
                Self.after(0.15) {
                    let soon2 = UserDefaults.standard.string(forKey: key) ?? "(还没记)"
                    Settings.hud = false
                    // 关悬浮窗时补写的那一次排在下一轮 run loop，隔一小会儿再读
                    Self.after(0.3) {
                        let afterClose = UserDefaults.standard.string(forKey: key) ?? "(还没记)"
                        let text = "hud 挪动后 0.15 秒设置里=\(soon)\n  再挪一次 0.15 秒后设置里=\(soon2)（应和上一行一样，还没记）\n  挪完马上关掉以后设置里=\(afterClose)（应是最后的位置，x 比一开始少 200）\n"
                        FileHandle.standardError.write(text.data(using: .utf8)!)
                        Settings.hud = wasOn
                        exit(0)
                    }
                }
            }
        }
    }

    /// 按当前勾选的指标调整悬浮窗高度，保持左上角不动
    private func fitHUD() {
        guard let panel = hud, panel.isVisible, let view = panel.contentView else { return }
        let size = view.fittingSize
        guard abs(size.height - view.frame.height) > 0.5 else { return }
        let frame = panel.frame
        panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: frame.width, height: size.height), display: true)
    }

    private func makeHUD() -> NSPanel {
        let visibleFrames = NSScreen.screens.map(\.visibleFrame)
        var frame = NSRect.zero
        if let saved = UserDefaults.standard.string(forKey: Settings.hudFrameKey) {
            frame = NSRectFromString(saved)
        }
        // 记着的位置要是不成形，或者落在屏幕外面（换了显示器、改了分辨率），就回到默认位置：
        // 不然悬浮窗开着，人却找不到它
        let usable = frame.width >= 100 && frame.height >= 60 ? Self.keptOnScreen(frame, visibleFrames: visibleFrames) : nil
        if let usable {
            frame = usable
        } else {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            frame = Self.keptOnScreen(NSRect(x: screen.maxX - 300, y: screen.maxY - 290, width: 250, height: 250), visibleFrames: visibleFrames)
                ?? NSRect(x: screen.maxX - 300, y: screen.maxY - 290, width: 250, height: 250)
        }

        let panel = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.contentView = NSHostingView(rootView: HUDView(model: model, settings: settings, theme: .shared))
        return panel
    }

    // MARK: - 调试

    /// 调试用：`--render` 模式下把菜单栏、主窗口、面板、悬浮窗各渲染成图片，并打印历史数据的统计
    @MainActor
    func renderSnapshots(to path: String) {
        func write(_ image: NSImage?, to file: String) {
            guard let image = image,
                  let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                print("渲染失败：\(file)")
                return
            }
            do {
                try png.write(to: URL(fileURLWithPath: file))
                print("已渲染：\(file)（\(Int(image.size.width))×\(Int(image.size.height))）")
            } catch {
                print("写入失败：\(file) \(error)")
            }
        }
        // 倍率默认 1；设 POWERBAR_RENDER_SCALE=2 出两倍图（README 里的界面图用它）
        func render<V: View>(_ view: V, width: CGFloat, height: CGFloat?) -> NSImage? {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
            renderer.proposedSize = ProposedViewSize(width: width, height: height)
            renderer.scale = ProcessInfo.processInfo.environment["POWERBAR_RENDER_SCALE"].flatMap { Double($0) } ?? 1
            return renderer.nsImage
        }
        // 离屏渲染不会画窗口背景，这里自己垫一层，否则黑色文字落在透明底上看不见；统一按浅色外观出图
        let light = NSAppearance(named: .aqua)!
        let dark = NSAppearance(named: .darkAqua)!
        let background = Color(nsColor: Self.resolved(.windowBackgroundColor, light))
        let base = path.hasSuffix(".png") ? String(path.dropLast(4)) : path
        // POWERBAR_BENCH=1：量一下菜单栏每秒更新一次、重画一次各要多少毫秒
        if ProcessInfo.processInfo.environment["POWERBAR_BENCH"] != nil {
            let content = self.content(level: 0)
            var start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<300 { canvas.update(content) }
            let update = (CFAbsoluteTimeGetCurrent() - start) * 1000 / 300
            let size = canvas.frame.size
            if let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                bitmap.size = size
                NSGraphicsContext.saveGraphicsState()
                let context = NSGraphicsContext(bitmapImageRep: bitmap)
                NSGraphicsContext.current = context
                start = CFAbsoluteTimeGetCurrent()
                for _ in 0..<300 { canvas.displayIgnoringOpacity(canvas.bounds, in: context!) }
                NSGraphicsContext.restoreGraphicsState()
                let draw = (CFAbsoluteTimeGetCurrent() - start) * 1000 / 300
                print(String(format: "bench 菜单栏 宽 %.0f：更新 %.3f ms，重画 %.3f ms（每秒各一次）", size.width, update, draw))
            }
        }
        // 菜单栏：浅色、深色、按下高亮三种样子
        write(Self.snapshot(canvas, appearance: .aqua, background: Self.resolved(.windowBackgroundColor, light)), to: base + "-status-light.png")
        write(Self.snapshot(canvas, appearance: .darkAqua, background: Self.resolved(.underPageBackgroundColor, dark)), to: base + "-status-dark.png")
        canvas.highlighted = true
        write(Self.snapshot(canvas, appearance: .aqua, background: Self.resolved(.windowBackgroundColor, light)), to: base + "-status-pressed.png")
        canvas.highlighted = false
        // 调试：POWERBAR_RENDER_STATUS_LEVELS=1,2,5 把精简到这几档的菜单栏各渲染一张
        if let levels = ProcessInfo.processInfo.environment["POWERBAR_RENDER_STATUS_LEVELS"] {
            for text in levels.split(separator: ",") {
                guard let target = Int(text) else { continue }
                setLevel(target)
                write(Self.snapshot(canvas, appearance: .aqua, background: Self.resolved(.windowBackgroundColor, light)),
                      to: base + "-status-level\(target).png")
                print("第 \(target) 档宽 \(Int(canvas.width))：\(levelNote() ?? "完整")")
            }
            setLevel(0)
        }
        write(Self.snapshot(MenuHeaderView(model: model), appearance: .aqua, background: Self.resolved(.controlBackgroundColor, light)), to: base + "-menu-header.png")
        // 调试：POWERBAR_RENDER_UPDATE 设了就摆出一个"有新版本"的样子（提示条和面板里那一行）
        if ProcessInfo.processInfo.environment["POWERBAR_RENDER_UPDATE"] != nil {
            Updater.shared.debugShowUpdate()
        }
        // 调试：POWERBAR_RENDER_FIT_NOTE 设了就摆出"菜单栏放不下、已自动精简"的那句提示
        if ProcessInfo.processInfo.environment["POWERBAR_RENDER_FIT_NOTE"] != nil {
            setLevel(2)
            LayoutState.shared.note = levelNote()
            print("提示：" + (levelNote() ?? ""))
        }
        // 没有功率数据时提示条会自己查原因；离屏渲染不会触发 onAppear，主队列的块在这里也跑不了，所以直接同步查一遍
        //（调试：POWERBAR_POWER_FILE 指向一个不存在的文件就能看到提示条）
        let installState = InstallState()
        if !model.powerFresh {
            let report = DaemonDoctor.run()
            installState.diagnosis = report.summary
            installState.report = report
            // 调试：POWERBAR_RENDER_INSTALL_FAIL 设了就顺带摆出一次"安装失败"的样子
            if ProcessInfo.processInfo.environment["POWERBAR_RENDER_INSTALL_FAIL"] != nil {
                installState.message = "安装失败：\n" + DaemonInstaller.installLogTail
            }
            print("提示条诊断：" + report.summary)
        }
        write(render(DashboardContent(model: model, settings: settings, updater: .shared, theme: .shared, installState: installState, chartRange: .constant(120))
                        .frame(width: 1000)
                        .background(background),
                    width: 1000, height: nil), to: base + ".png")
        // 面板两个页面各渲染一张
        for tab in PanelTab.allCases {
            panelState.tab = tab
            panelState.prepareToShow()
            panelState.appeared = true
            write(render(PopoverView(model: model, settings: settings, state: panelState, updater: .shared, theme: .shared, onOpenDashboard: {})
                            .frame(width: 380)
                            .background(background),
                        width: 380, height: nil), to: base + "-popover" + (tab == .monitor ? "" : "-settings") + ".png")
        }
        panelState.tab = .monitor
        write(render(HUDView(model: model, settings: settings, theme: .shared)
                        .padding(12)
                        .background(background),
                    width: 274, height: nil), to: base + "-hud.png")

        print("history " + [
            model.summary(model.cpuHistory, "cpu"),
            model.summary(model.gpuHistory, "gpu"),
            model.summary(model.memHistory, "mem"),
            model.summary(model.netInHistory, "netIn"),
            model.summary(model.cpuTempHistory, "cpuTemp"),
            model.summary(model.gpuTempHistory, "gpuTemp"),
        ].joined(separator: " | "))
        print("sensors(\(model.sensors.count)) " + [
            "CPU \(model.coreTemps.compactMap { $0.value.map { String(format: "%.1f", $0) } }.joined(separator: " "))",
            "GPU 平均 \(model.gpuTemp.map { String(format: "%.1f", $0) } ?? "-") 最高 \(model.gpuMaxTemp.map { String(format: "%.1f", $0) } ?? "-")",
            "内存 \(model.memoryTemp.map { String(format: "%.1f", $0) } ?? "-")",
            "硬盘 \(model.ssdTemp.map { String(format: "%.1f", $0) } ?? "-")",
        ].joined(separator: " | "))
        print("fans \(model.fans) rpm, systemPower \(model.systemPower.map { String(format: "%.2f W", $0) } ?? "-"), battery \(model.battery.map { "\($0.stateText) \($0.percentage)% in=\($0.inputPower.map { String(format: "%.2fW", $0) } ?? "-") batt=\($0.batteryPower.map { String(format: "%.2fW", $0) } ?? "-")" } ?? "-"), stress running=\(model.stressRunning) elapsed=\(String(format: "%.0f", model.stressElapsed))s")
        print("status 宽 \(Int(canvas.width))：\"\(canvas.summary)\"")
    }

    /// 动态颜色（随深浅外观变的那些）在指定外观下的实际值
    private static func resolved(_ color: NSColor, _ appearance: NSAppearance) -> NSColor {
        var result = color
        appearance.performAsCurrentDrawingAppearance { result = color.usingColorSpace(.deviceRGB) ?? color }
        return result
    }

    /// 把不在窗口里的视图按指定的外观画成图片
    private static func snapshot(_ view: NSView, appearance: NSAppearance.Name, background: NSColor) -> NSImage? {
        let size = view.frame.size
        guard size.width > 1, size.height > 1,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size
        let previous = view.appearance
        view.appearance = NSAppearance(named: appearance)
        defer { view.appearance = previous }
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current = context
        // 动态颜色（文字、背景）按指定的外观来解析，而不是按系统现在用的外观
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            background.setFill()
            NSRect(origin: .zero, size: size).fill()
            view.displayIgnoringOpacity(view.bounds, in: context!)
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }

    /// 调试用：把面板打开并一直开着；2 秒后往 stderr 报一下它是不是真的开着
    func debugShowPopover() {
        showPopover()
        Self.after(2) {
            let text = "popover shown=\(self.popover.isShown ? 1 : 0) active=\(NSApp.isActive ? 1 : 0)\n"
            FileHandle.standardError.write(text.data(using: .utf8)!)
        }
    }

    /// 调试用：POWERBAR_SELFTEST=popover-cycle。把面板打开、关掉，来回几次，每次报一行：面板是不是真的开了、
    /// 尺寸、开始关到收到关闭通知隔了多久、界面拆没拆干净（上一个界面控制器释放了没有）、这时进程占多少内存。
    /// 面板窗口是透明的也不接收鼠标事件，屏幕上看不见，不耽误正在用这台电脑的人。
    /// 面板关掉以后界面要是没拆干净，内存会一次比一次多
    func debugPopoverCycles(_ count: Int = 5) {
        FileHandle.standardError.write("popover-cycle 开始：内存=\(Self.memoryFootprintMB())MB\n".data(using: .utf8)!)
        func cycle(_ index: Int) {
            debugCloseStarted = nil
            debugCloseLatency = nil
            debugHiddenPopover = true
            showPopover()
            debugHiddenPopover = false
            weak let previousHost = popover.contentViewController
            let shownRightAway = popover.isShown
            let sizeRightAway = popover.contentSize
            Self.after(0.6) {
                let shown = self.popover.isShown
                let size = self.popover.contentSize
                self.debugCloseStarted = CACurrentMediaTime()
                self.debugCloseCount = 0
                self.popover.performClose(nil)
                Self.after(1.5) {
                    let released = previousHost == nil
                    let tornDown = self.popover.contentViewController == nil
                    let line = String(format: "popover-cycle %d/%d 刚打开时开着=%d 半秒后还开着=%d 打开时尺寸=%.0fx%.0f 半秒后=%.0fx%.0f 关闭通知=%d个 延迟=%.0fms 界面已拆=%d 旧界面已释放=%d 内存=%.1fMB\n",
                                      index, count, shownRightAway ? 1 : 0, shown ? 1 : 0, sizeRightAway.width, sizeRightAway.height, size.width, size.height,
                                      self.debugCloseCount, (self.debugCloseLatency ?? -1) * 1000,
                                      tornDown ? 1 : 0, released ? 1 : 0, Self.memoryFootprintMB())
                    FileHandle.standardError.write(line.data(using: .utf8)!)
                    if index < count { cycle(index + 1) } else { self.reopenMidClose() }
                }
            }
        }
        cycle(1)
    }

    /// 调试用：面板关到一半又点开（手快连点两下菜单栏）。这时它应该照常开着，状态也记着"开着"
    private func reopenMidClose() {
        debugHiddenPopover = true
        showPopover()
        Self.after(0.12) {
            self.debugCloseCount = 0
            self.popover.performClose(nil)
            Self.after(0.12) { self.showPopover() }
            Self.after(1.5) {
                let shown = self.popover.isShown
                let state = self.panelState.shown
                let highlighted = self.canvas.highlighted
                let lateCloses = self.debugCloseCount
                self.debugCloseCount = 0
                self.popover.performClose(nil)
                Self.after(1.5) {
                    let line = String(format: "popover-cycle 关到一半又打开：1.5 秒后面板开着=%d 状态记着打开=%d 菜单栏高亮=%d 这期间来的关闭通知=%d；再关掉以后的关闭通知=%d 界面已拆=%d 内存=%.1fMB\n",
                                      shown ? 1 : 0, state ? 1 : 0, highlighted ? 1 : 0, lateCloses, self.debugCloseCount,
                                      self.popover.contentViewController == nil ? 1 : 0, Self.memoryFootprintMB())
                    FileHandle.standardError.write(line.data(using: .utf8)!)
                    exit(0)
                }
            }
        }
    }

    /// 这个进程此刻占着的物理内存，和"活动监视器"里"内存"那一栏是同一个数
    private static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// 调试用：验证菜单栏、下拉面板、右键菜单、主窗口和悬浮窗都能正常构建，
    /// 并且面板和菜单关掉以后 PowerBar 不再留在前台（留在前台的话，用户按 ⌘Q 会把它退掉）
    func selfTest() {
        let statusSummary = canvas.summary
        let statusWidth = canvas.width
        let started = Self.activeInfo()
        // 拿访达当"之前的程序"：先把它叫到前台，模拟用户正在用别的程序时点了状态栏
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        Self.after(0.8) {
            let beforePopover = Self.activeInfo()
            self.showPopover()
            let popoverSize = self.popover.contentSize
            Self.after(1.2) {
                let duringPopover = Self.activeInfo()
                let popoverOpen = self.popover.isShown && self.canvas.highlighted
                self.popover.performClose(nil)
                Self.after(0.8) {
                    let afterPopover = Self.activeInfo()
                    // popUp 会一直卡到菜单关闭为止，采样和收起菜单都只能靠定时器
                    self.duringMenu = "(没采到)"
                    Self.after(0.7) { self.duringMenu = Self.activeInfo() }
                    Self.after(1.5) { self.contextMenu?.cancelTracking() }
                    self.showContextMenu()
                    Self.after(0.5) {
                        let afterMenu = Self.activeInfo()
                        let menuInfo = self.lastMenuInfo
                        self.showDashboard()
                        Self.after(0.8) {
                            let duringDashboard = Self.activeInfo()
                            let dashboardSize = self.dashboard?.contentSize ?? .zero
                            let dashboardVisible = self.dashboard?.isVisible ?? false
                            // 程序菜单里的"退出"：主窗口是当前窗口时才可用
                            let quitWithDashboard = Self.quitItemEnabled()
                            self.dashboard?.appToRestore = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
                            self.dashboard?.close()
                            Self.after(0.8) {
                                let afterDashboard = Self.activeInfo()
                                Settings.hud = true
                                let hudFrame = self.hud?.frame ?? .zero
                                let hudView = self.hud?.contentView != nil
                                Settings.hud = false
                                let quitWithoutDashboard = Self.quitItemEnabled()
                                // 模拟用户在没有主窗口时按 ⌘Q：修复后进程应该还在
                                if let keyQ = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                                               characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12) {
                                    NSApp.mainMenu?.performKeyEquivalent(with: keyQ)
                                }
                                let aliveAfterCmdQ = "还在运行"

                                // 写 stderr：NSLog 在 stderr 不是终端时只进系统日志，命令行里看不到
                                let report = String(format: "PowerBar selfTest 菜单栏宽=%.0f 读数=%@\n  面板=%@ 打开=%d  主窗口=%@ 可见=%d  悬浮窗=%@ 视图=%d\n  右键菜单：%@\n  程序菜单的退出项：主窗口开着时可用=%d，关掉后可用=%d，这时按 ⌘Q 后进程=%@\n  active: start=%@\n  active: before popover=%@\n  active: popover open=%@\n  active: popover closed=%@\n  active: menu tracking=%@\n  active: menu closed=%@\n  active: dashboard open=%@\n  active: dashboard closed=%@\n",
                                                    statusWidth, statusSummary,
                                                    NSStringFromSize(popoverSize), popoverOpen ? 1 : 0,
                                                    NSStringFromSize(dashboardSize), dashboardVisible ? 1 : 0,
                                                    NSStringFromRect(hudFrame), hudView ? 1 : 0,
                                                    menuInfo,
                                                    quitWithDashboard ? 1 : 0, quitWithoutDashboard ? 1 : 0, aliveAfterCmdQ,
                                                    started, beforePopover, duringPopover, afterPopover, self.duringMenu, afterMenu,
                                                    duringDashboard, afterDashboard)
                                FileHandle.standardError.write(report.data(using: .utf8)!)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 程序菜单里的"退出"现在可不可用（先让菜单把各项校验一遍）
    private static func quitItemEnabled() -> Bool {
        let menu = NSApp.mainMenu?.items.first?.submenu
        menu?.update()
        return menu?.items.first { $0.action == #selector(AppDelegate.quit) }?.isEnabled ?? false
    }

    /// 延后执行。用定时器而不是 asyncAfter：右键菜单跟踪期间主队列的块不跑，挂在 common 模式上的定时器才会触发
    private static func after(_ seconds: TimeInterval, _ block: @escaping () -> Void) {
        RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in block() }, forMode: .common)
    }

    /// 调试用：右键菜单跟踪期间采到的前台信息
    private var duringMenu = ""

    private static func activeInfo() -> String {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        return "PowerBarActive=\(NSApp.isActive ? 1 : 0) frontmost=\(front)"
    }
}
