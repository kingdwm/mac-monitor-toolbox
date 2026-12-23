import AppKit

/// 普通 App 的菜单栏：PowerBar / 显示 / 窗口。
enum MainMenu {
    static func build(delegate: AppDelegate) -> NSMenu {
        let main = NSMenu()

        let appItem = main.addItem(withTitle: "PowerBar", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "PowerBar")
        appMenu.addItem(withTitle: "关于 PowerBar", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "").image = icon("info.circle")
        // 查更新的动作在 AppDelegate 里：菜单项的 target 要指过去。查完用对话框或者主窗口告诉结果
        let updateItem = appMenu.addItem(withTitle: "检查更新…", action: #selector(AppDelegate.checkForUpdates), keyEquivalent: "")
        updateItem.target = delegate
        updateItem.image = icon("arrow.triangle.2.circlepath")
        appMenu.addItem(.separator())
        // 隐藏和退出都交给 AppDelegate 校验：没有主窗口时 ⌘H、⌘Q 多半是想操作别的程序
        let hideItem = appMenu.addItem(withTitle: "隐藏 PowerBar", action: #selector(AppDelegate.hide), keyEquivalent: "h")
        hideItem.target = delegate
        hideItem.image = icon("eye.slash")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        hideOthers.image = icon("eye.slash")
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "").image = icon("eye")
        appMenu.addItem(.separator())
        let quitItem = appMenu.addItem(withTitle: "退出 PowerBar", action: #selector(AppDelegate.quit), keyEquivalent: "q")
        quitItem.target = delegate
        quitItem.image = icon("power")
        appItem.submenu = appMenu

        let showItem = main.addItem(withTitle: "显示", action: nil, keyEquivalent: "")
        let showMenu = NSMenu(title: "显示")
        @discardableResult
        func show(_ title: String, _ symbol: String, _ action: Selector, _ key: String) -> NSMenuItem {
            let item = showMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.image = icon(symbol)
            return item
        }
        show("主窗口", "macwindow", #selector(AppDelegate.toggleDashboard), "1")
        show("桌面悬浮窗", "rectangle.on.rectangle", #selector(AppDelegate.toggleHUD), "2")
        // 标题（开始/停止烤机）在 AppDelegate.validateMenuItem 里按状态改
        show("开始烤机", "flame", #selector(AppDelegate.toggleStress), "3")
        showMenu.addItem(.separator())
        show("释放内存", "memorychip", #selector(AppDelegate.releaseMemory), "")
        show("打开活动监视器", "waveform.path.ecg", #selector(AppDelegate.openActivityMonitor), "")
        showItem.submenu = showMenu

        let windowItem = main.addItem(withTitle: "窗口", action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m").image = icon("arrow.down.right.square")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.zoom(_:)), keyEquivalent: "").image = icon("arrow.up.left.square")
        windowItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        return main
    }

    /// 菜单条目用的图标：模板图，颜色跟着菜单文字走
    static func icon(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
        image?.isTemplate = true
        return image
    }
}
