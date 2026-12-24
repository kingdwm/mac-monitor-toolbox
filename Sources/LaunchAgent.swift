import Foundation

/// 开机自启：在 ~/Library/LaunchAgents 放一个 RunAtLoad 的 plist，下次登录由 launchd 后台拉起（不开主窗口）。
enum LaunchAgent {
    static let label = "com.damowangking.powerbar.app"
    private static var path: String { NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist" }

    static var isEnabled: Bool { FileManager.default.fileExists(atPath: path) }

    /// App 换了位置（比如从 ~/Applications 搬到 /Applications）时，把 plist 里的路径更新掉。
    /// 只有 plist 里记着的那个位置已经没有了才改。否则从安装镜像里运行一次、或者另开一份别的副本，
    /// 开机自启就被改到那份临时的上面去了，推出镜像以后它也就不存在了
    static func synchronize() {
        guard isEnabled, let executable = Bundle.main.executablePath else { return }
        let recorded = plistExecutable() ?? ""
        guard recorded != executable, !FileManager.default.fileExists(atPath: recorded) else { return }
        guard isSettled else { return }
        write(executable: executable)
    }

    /// 现在运行的这份在不在固定的位置上：从安装镜像里运行的、被系统挪到临时位置运行的（App Translocation）都不算
    private static var isSettled: Bool {
        let path = Bundle.main.bundleURL.path
        return !path.hasPrefix("/Volumes/") && !path.contains("/AppTranslocation/")
    }

    static func setEnabled(_ enabled: Bool) {
        let fm = FileManager.default
        if enabled {
            guard let executable = Bundle.main.executablePath else { return }
            try? fm.createDirectory(atPath: NSHomeDirectory() + "/Library/LaunchAgents", withIntermediateDirectories: true)
            write(executable: executable)
        } else {
            _ = launchctl(["bootout", "gui/\(getuid())", path])
            try? fm.removeItem(atPath: path)
        }
    }

    private static func write(executable: String) {
        let contents: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable, "--background"],
            "RunAtLoad": true,
            "ProcessType": "Interactive",
        ]
        // 交给系统去生成：自己拼 XML 的话，路径里有 & < 这样的字符就拼出一个打不开的 plist
        guard let data = try? PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0) else { return }
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private static func plistExecutable() -> String? {
        guard let data = FileManager.default.contents(atPath: path),
              let dictionary = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let arguments = dictionary["ProgramArguments"] as? [String] else { return nil }
        return arguments.first
    }

    @discardableResult
    private static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        do {
            try process.run()
        } catch {
            return -1
        }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
