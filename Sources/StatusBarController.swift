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

/// 菜单栏文字、下拉面板、主窗口、桌面悬浮窗和右键菜单。
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let model: MonitorModel
    private let settings = SettingsStore()
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var dashboard: DashboardController?
    private var hud: NSPanel?
    private var cancellables = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []

    private let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)

    init(model: MonitorModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        statusItem.autosaveName = "com.damowangking.powerbar"
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.contentViewController = NSHostingController(rootView: PopoverView(model: model, settings: settings) { [weak self] in
            self?.showDashboard()
        })
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        model.objectWillChange
            .sink { [weak self] _ in self?.scheduleRender() }
            .store(in: &cancellables)
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.render()
            self?.syncHUD()
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSPanel, window === self?.hud else { return }
            UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Settings.hudFrameKey)
        })

        render()
        syncHUD()
    }

    // MARK: - 主窗口

    var dashboardVisible: Bool { dashboard?.isVisible ?? false }

    /// 调试用：渲染模式下不显示菜单栏项，免得和正式运行的实例重复
    func hideStatusBarItem() {
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    func showDashboard() {
        if dashboard == nil {
            dashboard = DashboardController(model: model, settings: settings)
        }
        dashboard?.show()
    }

    func toggleDashboard() {
        if dashboard == nil {
            dashboard = DashboardController(model: model, settings: settings)
        }
        dashboard?.toggle()
    }

    // MARK: - 菜单栏文字

    /// 模型每秒变十几次，每次都会通知过来；合并到下一轮主线程循环只重画一次
    private var renderScheduled = false

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.renderScheduled = false
            self.render()
            self.fitHUD()
        }
    }

    private func render() {
        guard let button = statusItem.button else { return }
        let parts = Metric.allCases.compactMap { metric -> (String, NSColor)? in
            guard Settings.statusEnabled(metric), metric.isAvailable(in: model) else { return nil }
            return statusPart(for: metric)
        }

        // 全部关闭时只留一个小图标，保证还能点开设置
        guard !parts.isEmpty else {
            button.attributedTitle = NSAttributedString(string: "")
            button.image = NSImage(systemSymbolName: "bolt.horizontal", accessibilityDescription: "PowerBar")
            return
        }
        button.image = nil

        let title = NSMutableAttributedString()
        for (index, part) in parts.enumerated() {
            if index > 0 {
                title.append(NSAttributedString(string: "   ", attributes: [.font: font]))
            }
            title.append(NSAttributedString(string: part.0, attributes: [.font: font, .foregroundColor: part.1]))
        }
        button.attributedTitle = title
        button.toolTip = "PowerBar：CPU/GPU 功率、频率与温度、整机功率、内存、网络（左键详情，右键菜单）"
    }

    /// 菜单栏里温度文字的颜色：正常黑、偏热橙、过热红
    private func heatNSColor(_ celsius: Double) -> NSColor {
        switch Fmt.heat(celsius) {
        case .normal: return .labelColor
        case .warm: return .systemOrange
        case .critical: return .systemRed
        }
    }

    private func statusPart(for metric: Metric) -> (String, NSColor)? {
        switch metric {
        case .cpuPower:
            return ("CPU " + (model.cpuMW.map(Fmt.wattsShort) ?? "--"), model.cpuMW == nil ? .secondaryLabelColor : .systemOrange)
        case .gpuPower:
            return ("GPU " + (model.gpuMW.map(Fmt.wattsShort) ?? "--"), model.gpuMW == nil ? .secondaryLabelColor : .systemGreen)
        case .cpuFreq:
            return ("CPU " + (model.cpuMHz.map(Fmt.freqShort) ?? "--"), model.cpuMHz == nil ? .secondaryLabelColor : .systemOrange)
        case .gpuFreq:
            return ("GPU " + (model.gpuMHz.map(Fmt.freqShort) ?? "--"), model.gpuMHz == nil ? .secondaryLabelColor : .systemGreen)
        case .cpuTemp:
            return ("CPU " + (model.cpuTemp.map(Fmt.tempShort) ?? "--"), model.cpuTemp.map(heatNSColor) ?? .secondaryLabelColor)
        case .gpuTemp:
            return ("GPU " + (model.gpuTemp.map(Fmt.tempShort) ?? "--"), model.gpuTemp.map(heatNSColor) ?? .secondaryLabelColor)
        case .ssdTemp:
            return ("硬盘 " + (model.ssdTemp.map(Fmt.tempShort) ?? "--"), .labelColor)
        case .systemPower:
            return ("整机 " + (model.systemPower.map { Fmt.wattsShort(Int($0 * 1000)) } ?? "--"), .systemPurple)
        case .memory:
            return ("内存 " + Fmt.bytesShort(model.mem.used), .systemBlue)
        case .network:
            return ("↓" + Fmt.rateShort(model.netIn) + " ↑" + Fmt.rateShort(model.netOut), .labelColor)
        }
    }

    // MARK: - 点击

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button, let view = popover.contentViewController?.view else { return }
        view.layoutSubtreeIfNeeded()
        popover.contentSize = view.fittingSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.becomeKey()
    }

    private func showContextMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "主窗口", action: #selector(toggleDashboardAction), keyEquivalent: "").state = dashboardVisible ? .on : .off
        menu.addItem(withTitle: "桌面悬浮窗", action: #selector(toggleHUD), keyEquivalent: "").state = Settings.hud ? .on : .off
        menu.addItem(withTitle: "开机自动启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "").state = LaunchAgent.isEnabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "释放内存", action: #selector(releaseMemory), keyEquivalent: "")
        let stressTitle = model.stressRunning ? "停止烤机" : (Settings.stressDuration.map { "烤机 \(Fmt.duration($0))" } ?? "烤机（手动停止）")
        let stressItem = menu.addItem(withTitle: stressTitle, action: #selector(toggleStress), keyEquivalent: "")
        stressItem.state = model.stressRunning ? .on : .off
        menu.addItem(withTitle: "打开活动监视器", action: #selector(openActivityMonitor), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 PowerBar", action: #selector(quit), keyEquivalent: "q")

        // 临时挂上菜单并点击，菜单关闭后再摘掉，避免状态栏项变成"点击即出菜单"模式
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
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
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - 桌面悬浮窗

    private func syncHUD() {
        if Settings.hud {
            if hud == nil { hud = makeHUD() }
            hud?.orderFrontRegardless()
            fitHUD()
        } else if let panel = hud {
            panel.orderOut(nil)
            panel.close()
            hud = nil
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
        var frame = NSRect.zero
        if let saved = UserDefaults.standard.string(forKey: Settings.hudFrameKey) {
            frame = NSRectFromString(saved)
        }
        if frame == .zero {
            let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            frame = NSRect(x: screen.maxX - 300, y: screen.maxY - 290, width: 250, height: 250)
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
        panel.contentView = NSHostingView(rootView: HUDView(model: model, settings: settings))
        return panel
    }

    /// 调试用：`--render` 模式下把主窗口、面板、悬浮窗各渲染成一张图片，并打印历史数据的统计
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
        func render<V: View>(_ view: V, width: CGFloat, height: CGFloat?) -> NSImage? {
            let renderer = ImageRenderer(content: view)
            renderer.proposedSize = ProposedViewSize(width: width, height: height)
            renderer.scale = 1
            return renderer.nsImage
        }
        // 离屏渲染不会画窗口背景，这里自己垫一层，否则黑色文字落在透明底上看不见
        let background = Color(nsColor: .windowBackgroundColor)
        let base = path.hasSuffix(".png") ? String(path.dropLast(4)) : path
        write(render(DashboardContent(model: model, settings: settings, installState: InstallState(), chartRange: .constant(120))
                        .frame(width: 1000)
                        .background(background),
                    width: 1000, height: nil), to: base + ".png")
        write(render(PopoverView(model: model, settings: settings, onOpenDashboard: {})
                        .frame(width: 360)
                        .background(background),
                    width: 360, height: nil), to: base + "-popover.png")
        write(render(HUDView(model: model, settings: settings)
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
        print("fans \(model.fans) rpm, systemPower \(model.systemPower.map { String(format: "%.2f W", $0) } ?? "-"), stress running=\(model.stressRunning) elapsed=\(String(format: "%.0f", model.stressElapsed))s")
        print("status \"\(statusItem.button?.title ?? "<nil>")\"")
    }

    /// 调试用：验证状态栏文字、下拉面板、主窗口和悬浮窗都能正常构建
    func selfTest() {
        render()
        let title = statusItem.button?.title ?? "<nil>"
        let width = statusItem.button?.frame.width ?? 0

        showPopover()
        let popoverSize = popover.contentSize
        let popoverWindow = popover.contentViewController?.view.window != nil
        popover.performClose(nil)

        let openedAtLaunch = dashboardVisible
        showDashboard()
        let dashboardSize = dashboard?.contentSize ?? .zero
        let dashboardWindow = dashboard?.isVisible ?? false

        Settings.hud = true
        let hudFrame = hud?.frame ?? .zero
        let hudView = hud?.contentView != nil
        Settings.hud = false

        NSLog("PowerBar selfTest title=\"%@\" width=%.0f popover=%@ window=%d dashboard=%@ visible=%d openedAtLaunch=%d hud=%@ view=%d dock=%d",
              title, width, NSStringFromSize(popoverSize), popoverWindow ? 1 : 0,
              NSStringFromSize(dashboardSize), dashboardWindow ? 1 : 0, openedAtLaunch ? 1 : 0,
              NSStringFromRect(hudFrame), hudView ? 1 : 0, NSApp.activationPolicy() == .regular ? 1 : 0)
    }
}
