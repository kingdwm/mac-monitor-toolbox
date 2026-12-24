import AppKit
import Foundation

/// 从安装镜像（DMG）里直接双击运行时，提议把自己装进"应用程序"。
/// 只有装在"应用程序"里，系统才会把它当作已安装的应用，在"应用"和聚焦搜索里列出来。
enum AppRelocator {
    /// 是不是从"临时位置"运行的：直接在安装镜像里双击运行的都算。
    /// 从网上下载来的镜像带着隔离标记，双击里面的 App 时系统并不真的从 /Volumes 里运行它，而是先挪到一个随机的只读位置
    /// （App Translocation，路径里有一段 /AppTranslocation/）再运行。只认 /Volumes 的话，下载来的镜像永远认不出来、永远不弹安装提示
    static var isRunningFromDiskImage: Bool {
        isTemporaryLocation(Bundle.main.bundleURL.path)
    }

    static func isTemporaryLocation(_ path: String) -> Bool {
        path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }

    /// 调试用：POWERBAR_AUTO_INSTALL=1 时不弹窗，直接安装
    static var autoInstall: Bool {
        ProcessInfo.processInfo.environment["POWERBAR_AUTO_INSTALL"] == "1"
    }

    /// 需要安装并（用户同意后）转去运行新副本时返回 true，调用方随后退出当前实例。
    static func installIfRunningFromDiskImage() -> Bool {
        guard isRunningFromDiskImage else { return false }
        AppDelegate.trace("从安装镜像里运行：\(Bundle.main.bundleURL.path)")

        if !autoInstall {
            let alert = NSAlert()
            alert.messageText = "把 PowerBar 装进“应用程序”文件夹？"
            alert.informativeText = "现在是直接在安装镜像里运行的。装进“应用程序”后，才能在“应用”和聚焦搜索里找到它，之后就可以推出这个镜像。"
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

        // 升级的时候，"应用程序"里那份旧的往往还开着。同一个 App 已经开着的话，系统打开新副本时只会把旧的调到前台，
        // 新装的这份打不开，用户只能自己去强制退出旧的。所以这里先请旧版本退出；8 秒内还不退的就强制结束
        // （用户已经选了"安装"，旧版本留着只会挡路）
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        for app in others { app.terminate() }
        let deadline = Date().addingTimeInterval(8)
        while others.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        for app in others where !app.isTerminated {
            AppDelegate.trace("旧版本 8 秒内没有退出，强制结束")
            app.forceTerminate()
        }

        // 一定要开一个新的实例：不留这一句的话，旧的还没退干净时系统又会把旧的调到前台
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: destination, configuration: configuration) { _, error in
            AppDelegate.trace("打开新副本：\(error.map { "\($0)" } ?? "已请求")")
        }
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
