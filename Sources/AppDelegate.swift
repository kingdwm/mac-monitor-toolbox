import AppKit

/// 是不是在用 `--render` 离屏渲染图片；这时界面不做动画，渲染出来的才是最终的样子
enum RenderMode {
    static var isActive = false
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// `--render` / `--window-shot`：采集 seconds 秒后把界面画成图片
    struct RenderRequest {
        let path: String
        let seconds: Double
    }

    private let launchInBackground: Bool
    private let renderRequest: RenderRequest?
    private let windowShot: RenderRequest?
    private var model: MonitorModel?
    private var controller: StatusBarController?

    init(launchInBackground: Bool, renderRequest: RenderRequest? = nil, windowShot: RenderRequest? = nil) {
        self.launchInBackground = launchInBackground
        self.renderRequest = renderRequest
        self.windowShot = windowShot
        RenderMode.isActive = renderRequest != nil || windowShot != nil
        super.init()
    }

    /// 正在把界面画成图片（两种方式都算）：这时不出网、不占程序坞
    private var isCapturing: Bool { renderRequest != nil || windowShot != nil }

    /// 调试：POWERBAR_DEBUG 设了就往 stderr 写一行，看启动走到哪一步了（AppRelocator 也用它）
    static func trace(_ text: String) {
        guard ProcessInfo.processInfo.environment["POWERBAR_DEBUG"] != nil else { return }
        FileHandle.standardError.write("trace \(String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))) \(text)\n".data(using: .utf8)!)
    }

    /// 上一次没有正常退出（崩溃、被强杀、断电）以后，系统在启动时会弹"要不要恢复窗口"的对话框，等有人去点；
    /// PowerBar 自己的启动代码（包括菜单栏项）排在它后面，于是一直没有图标。
    /// 所以启动后的头两秒里盯着：这个阶段 PowerBar 自己还没弹过任何对话框，模态窗口只可能是它，替用户选"不重新打开"。
    /// 窗口的位置 PowerBar 自己记着（frameAutosaveName），用不着系统恢复
    private var launchWatch: Timer?

    private func watchForRestorePrompt() {
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.dismissRestorePromptIfAny() }
        // 对话框开着的时候主线程在模态循环里，只有 modalPanel 模式的定时器会触发
        RunLoop.main.add(timer, forMode: .modalPanel)
        RunLoop.main.add(timer, forMode: .common)
        launchWatch = timer
    }

    private func dismissRestorePromptIfAny() {
        guard let window = NSApp.modalWindow else { return }
        var buttons: [NSButton] = []
        func collect(_ view: NSView) {
            if let button = view as? NSButton { buttons.append(button) }
            view.subviews.forEach(collect)
        }
        if let content = window.contentView { collect(content) }
        Self.trace("启动时被对话框挡住了：\(window.title) \(window.frame.size) 按钮 \(buttons.map { "\($0.title)[\($0.keyEquivalent == "\r" ? "默认" : "")]" })")
        // 选"不重新打开窗口"。这个对话框里它排在第一个，"重新打开"才是默认按钮（对应回车键）：两个办法选到的是同一个。
        // 带问号的是帮助按钮，不算
        let choices = buttons.filter { $0.keyEquivalent != "?" && !$0.title.isEmpty }
        if choices.count >= 2, let decline = choices.first(where: { $0.keyEquivalent.lowercased() != "\r" }) {
            decline.performClick(nil)
        } else {
            // 认不出按钮就干脆中止这个模态循环，别让启动一直卡着
            NSApp.abortModal()
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Self.trace("applicationWillFinishLaunching")
        watchForRestorePrompt()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.trace("applicationDidFinishLaunching")
        // 走到这里说明启动过了系统那一步，不用再盯了（以后模态对话框都是 PowerBar 自己的）
        launchWatch?.invalidate()
        launchWatch = nil
        NSApp.mainMenu = MainMenu.build(delegate: self)
        NSApp.setActivationPolicy(Settings.dockIcon && !isCapturing ? .regular : .accessory)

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
        // 画图的时候不出网
        if !isCapturing {
            Updater.shared.startAutomaticChecks()
        }

        // 调试用：POWERBAR_RENDER_STRESS=running 时渲染"烤机进行中"的界面，=report 时渲染烤完后的结果
        if isCapturing, let mode = ProcessInfo.processInfo.environment["POWERBAR_RENDER_STRESS"] {
            model.startStress(seconds: 300)
            if mode == "report" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { model.stopStress(reason: .timeout) }
            }
        }

        if let request = windowShot {
            // `--window-shot`：主窗口按真实样子画（输入框这类系统控件离屏渲染画不出来）
            controller.hideStatusBarItem()
            // 调试：POWERBAR_RENDER_UPDATE 设了就摆出"有新版本"的提示条（和 --render 一样）
            if ProcessInfo.processInfo.environment["POWERBAR_RENDER_UPDATE"] != nil {
                Updater.shared.debugShowUpdate()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + request.seconds) {
                controller.dashboardWindowShot(to: request.path)
            }
            return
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
        // =popover 时只把面板打开并一直开着（量面板开着时的 CPU 占用）；
        // =update 时（配 POWERBAR_UPDATE_CURRENT=0.5.2 假装自己是旧版本）等查到新版本后点一次"立即更新"，
        // 把下载、校验、替换、重启整个走一遍
        if let mode = ProcessInfo.processInfo.environment["POWERBAR_SELFTEST"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if mode == "popover" {
                    controller.debugShowPopover()
                } else if mode == "popover-cycle" {
                    // 面板开关几个来回：要真的开得出来，关掉以后界面要拆干净、内存不涨（屏幕上看不见面板）
                    controller.debugPopoverCycles(Int(ProcessInfo.processInfo.environment["POWERBAR_POPOVER_CYCLES"] ?? "") ?? 5)
                } else if mode == "hud" {
                    controller.debugHUDFrame()
                } else if mode == "1" {
                    controller.selfTest()
                } else if mode == "status" {
                    // 菜单栏项放不放得下：每秒报一次它的状态，5 秒后退出
                    var tick = 0
                    let timer = Timer(timeInterval: 1, repeats: true) { _ in
                        controller.printStatusBarState(tick: tick)
                        tick += 1
                        if tick >= 5 { exit(0) }
                    }
                    RunLoop.main.add(timer, forMode: .common)
                }
            }
        }
        if ProcessInfo.processInfo.environment["POWERBAR_SELFTEST"] == "update" { testUpdate() }
        // 调试：POWERBAR_SELFTEST=crash 启动 2 秒后故意崩溃，用来看下一次启动时系统弹的"要不要恢复窗口"能不能被自动关掉
        if ProcessInfo.processInfo.environment["POWERBAR_SELFTEST"] == "crash" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                fatalError("调试：故意崩溃")
            }
        }
    }

    /// 调试用：见上面 POWERBAR_SELFTEST=update 的说明
    private func testUpdate() {
        let updater = Updater.shared
        updater.check(manual: false)
        func waitForRelease(_ attempts: Int) {
            if let release = updater.available {
                FileHandle.standardError.write("测更新：查到 \(release.tag)，开始下载并安装\n".data(using: .utf8)!)
                updater.downloadAndInstall()
            } else if attempts > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { waitForRelease(attempts - 1) }
            } else {
                FileHandle.standardError.write("测更新：没等到新版本，状态 \(updater.phase)\n".data(using: .utf8)!)
            }
        }
        waitForRelease(20)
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

    // 程序菜单里的"检查更新"：查完用对话框或者主窗口告诉结果
    @objc func checkForUpdates() {
        controller?.appToRestore = nil
        Updater.shared.check(manual: false, announce: true)
    }

    // "关于"面板：版本、版权和致谢（Credits.html）都从 App 包里读
    @objc func showAbout() {
        controller?.appToRestore = nil
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    /// 调试用：`--render-about <png>` 打开"关于"面板，等它画好以后渲染成图片
    static func renderAbout(to path: String) {
        // 这个函数跑在 app.run() 之前，NSApplication 要在这里先建出来（直接用全局的 NSApp 还是空的）
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.orderFrontStandardAboutPanel(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            // 面板是普通窗口，内容视图外面还有一层带圆角阴影的边框，连它一起画
            guard let window = app.windows.first(where: { $0.isVisible }),
                  let view = window.contentView?.superview,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                FileHandle.standardError.write("没找到关于面板\n".data(using: .utf8)!)
                exit(1)
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            do {
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                print("已渲染：\(path)（\(Int(view.bounds.width))×\(Int(view.bounds.height))）")
                exit(0)
            } catch {
                FileHandle.standardError.write("写入失败：\(error)\n".data(using: .utf8)!)
                exit(1)
            }
        }
        app.run()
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
