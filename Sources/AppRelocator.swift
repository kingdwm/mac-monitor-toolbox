import AppKit
import Foundation

/// 从安装镜像（DMG）里直接双击运行时，提议把自己装进"应用程序"。
/// 只有装在"应用程序"里，系统才会把它当作已安装的应用，在"应用"和聚焦搜索里列出来。
enum AppRelocator {
    static var isRunningFromDiskImage: Bool {
        Bundle.main.bundleURL.path.hasPrefix("/Volumes/")
    }

    /// 调试用：POWERBAR_AUTO_INSTALL=1 时不弹窗，直接安装
    static var autoInstall: Bool {
        ProcessInfo.processInfo.environment["POWERBAR_AUTO_INSTALL"] == "1"
    }

    /// 需要安装并（用户同意后）转去运行新副本时返回 true，调用方随后退出当前实例。
    static func installIfRunningFromDiskImage() -> Bool {
        guard isRunningFromDiskImage else { return false }

        if !autoInstall {
            let alert = NSAlert()
            alert.messageText = "把 PowerBar 装进“应用程序”文件夹？"
            alert.informativeText = "现在是从安装镜像里运行的。装进“应用程序”后，才能在“应用”和聚焦搜索里找到它，之后就可以推出这个镜像。"
            alert.addButton(withTitle: "安装到应用程序")
            alert.addButton(withTitle: "仍从镜像运行")
            alert.alertStyle = .informational
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }

        guard let destination = copyToApplications() else {
            if !autoInstall {
                let failure = NSAlert()
                failure.messageText = "没能装进“应用程序”文件夹"
                failure.informativeText = "可以手动把 PowerBar 拖进“应用程序”，或者用 install.sh 安装。"
                failure.addButton(withTitle: "好")
                failure.runModal()
            }
            return false
        }

        // 升级的时候，"应用程序"里那份旧的往往还开着。它不退的话，系统只会把旧的调到前台，新装的这份打不开。
        // 所以先请它们退出，等到真的退了再打开新副本
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        for app in others { app.terminate() }
        let deadline = Date().addingTimeInterval(5)
        while others.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }

        NSWorkspace.shared.openApplication(at: destination, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        return true
    }

    /// 把当前的 App 包复制到 /Applications（不可写时退回 ~/Applications），返回新位置
    private static func copyToApplications() -> URL? {
        let fileManager = FileManager.default
        let candidates = ["/Applications", NSHomeDirectory() + "/Applications"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent("PowerBar.app") }
        guard let destination = candidates.first(where: { fileManager.isWritableFile(atPath: $0.deletingLastPathComponent().path) }) else { return nil }
        try? fileManager.removeItem(at: destination)
        do {
            try fileManager.copyItem(at: Bundle.main.bundleURL, to: destination)
            return destination
        } catch {
            return nil
        }
    }
}
