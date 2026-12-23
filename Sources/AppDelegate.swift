import AppKit

/// 是不是在用 `--render` 离屏渲染图片；这时界面不做动画，渲染出来的才是最终的样子
enum RenderMode {
    static var isActive = false
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// `--render`：采集 seconds 秒后把界面渲染成图片
    struct RenderRequest {
        let path: String
        let seconds: Double
    }

    private let launchInBackground: Bool
    private let renderRequest: RenderRequest?
    private var model: MonitorModel?
    private var controller: StatusBarController?

    init(launchInBackground: Bool, renderRequest: RenderRequest? = nil) {
        self.launchInBackground = launchInBackground
        self.renderRequest = renderRequest
        RenderMode.isActive = renderRequest != nil
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build(delegate: self)
        NSApp.setActivationPolicy(Settings.dockIcon && renderRequest == nil ? .regular : .accessory)

        // 从安装镜像里直接运行时，先提议装进"应用程序"；装好了就转去运行新副本，这个实例退出
        if AppRelocator.installIfRunningFromDiskImage() {
            NSApp.terminate(nil)
            return
        }

        LaunchAgent.synchronize()

        let model = MonitorModel()
        let controller = StatusBarController(model: model)
        self.model = model
        self.controller = controller
        model.start()

        // 调试用：POWERBAR_RENDER_STRESS=running 时渲染"烤机进行中"的界面，=report 时渲染烤完后的结果
        if renderRequest != nil, let mode = ProcessInfo.processInfo.environment["POWERBAR_RENDER_STRESS"] {
            model.startStress(seconds: 300)
            if mode == "report" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { model.stopStress(reason: .timeout) }
            }
        }

        if let request = renderRequest {
            controller.hideStatusBarItem()
            DispatchQueue.main.asyncAfter(deadline: .now() + request.seconds) {
                Task { @MainActor in
                    controller.renderSnapshots(to: request.path)
                    exit(0)
                }
            }
            return
        }

        if !launchInBackground {
            DispatchQueue.main.async { controller.showDashboard() }
        }

        // 调试用：POWERBAR_SELFTEST=1 时等 3 秒后把面板、主窗口和悬浮窗各打开一次并打印结果；
        // =popover 时只把面板打开并一直开着（量面板开着时的 CPU 占用）
        if let mode = ProcessInfo.processInfo.environment["POWERBAR_SELFTEST"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if mode == "popover" { controller.debugShowPopover() } else { controller.selfTest() }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关掉主窗口后继续留在菜单栏
        false
    }

    // 点击程序坞图标时重新打开主窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller?.showDashboard()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.stopStress()
        model?.stop()
    }

    // MARK: - 菜单动作

    @objc func toggleDashboard() {
        controller?.toggleDashboard()
    }

    @objc func toggleHUD() {
        Settings.hud.toggle()
    }

    /// 开始或停止烤机；开始时用主窗口里选的时长
    @objc func toggleStress() {
        if model?.stressRunning == true {
            model?.stopStress()
        } else {
            model?.startStress(seconds: Settings.stressDuration)
        }
    }

    @objc func releaseMemory() {
        model?.releaseMemory()
    }

    @objc func openActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    // 程序菜单里的隐藏和退出（菜单项的 target 是这里，下面的校验才管得到它们）
    @objc func hide(_ sender: Any?) {
        NSApp.hide(sender)
    }

    @objc func quit(_ sender: Any?) {
        NSApp.terminate(sender)
    }

    // 要声明遵循 NSMenuItemValidation，这个方法才会暴露给 AppKit；不声明的话它从来不会被调用
    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(hide), #selector(quit):
            // PowerBar 用完面板以后常常还留在前台，用户接着按 ⌘H、⌘Q 多半是想操作别的程序；
            // 只有主窗口是当前窗口时才响应，要退出用状态栏的右键菜单
            return controller?.dashboardIsKey ?? false
        case #selector(toggleHUD):
            menuItem.state = Settings.hud ? .on : .off
        case #selector(toggleDashboard):
            menuItem.state = (controller?.dashboardVisible ?? false) ? .on : .off
        case #selector(toggleStress):
            let running = model?.stressRunning == true
            menuItem.title = running ? "停止烤机" : (Settings.stressDuration.map { "开始烤机（\(Fmt.duration($0))）" } ?? "开始烤机（手动停止）")
            menuItem.state = running ? .on : .off
        default:
            break
        }
        return true
    }
}
