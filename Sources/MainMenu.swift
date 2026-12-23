import AppKit

/// 普通 App 的菜单栏：PowerBar / 显示 / 窗口。
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        let appItem = main.addItem(withTitle: "PowerBar", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "PowerBar")
        appMenu.addItem(withTitle: "关于 PowerBar", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 PowerBar", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 PowerBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let showItem = main.addItem(withTitle: "显示", action: nil, keyEquivalent: "")
        let showMenu = NSMenu(title: "显示")
        showMenu.addItem(withTitle: "主窗口", action: #selector(AppDelegate.toggleDashboard), keyEquivalent: "1")
        showMenu.addItem(withTitle: "桌面悬浮窗", action: #selector(AppDelegate.toggleHUD), keyEquivalent: "2")
        // 标题（开始/停止烤机）在 AppDelegate.validateMenuItem 里按状态改
        showMenu.addItem(withTitle: "开始烤机", action: #selector(AppDelegate.toggleStress), keyEquivalent: "3")
        showMenu.addItem(.separator())
        showMenu.addItem(withTitle: "释放内存", action: #selector(AppDelegate.releaseMemory), keyEquivalent: "")
        showMenu.addItem(withTitle: "打开活动监视器", action: #selector(AppDelegate.openActivityMonitor), keyEquivalent: "")
        showItem.submenu = showMenu

        let windowItem = main.addItem(withTitle: "窗口", action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.zoom(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        return main
    }
}
