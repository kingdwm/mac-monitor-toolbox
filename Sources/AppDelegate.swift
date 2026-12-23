import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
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
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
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

        // 调试用：POWERBAR_SELFTEST=1 时等 3 秒后把面板、主窗口和悬浮窗各打开一次并打印结果
        if ProcessInfo.processInfo.environment["POWERBAR_SELFTEST"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { controller.selfTest() }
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

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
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
