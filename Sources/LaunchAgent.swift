import Foundation

/// 开机自启：在 ~/Library/LaunchAgents 放一个 RunAtLoad 的 plist，下次登录由 launchd 后台拉起（不开主窗口）。
enum LaunchAgent {
    static let label = "com.damowangking.powerbar.app"
    private static var path: String { NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist" }

    static var isEnabled: Bool { FileManager.default.fileExists(atPath: path) }

    /// App 换了位置（比如从 ~/Applications 搬到 /Applications）时，把 plist 里的路径更新掉
    static func synchronize() {
        guard isEnabled, let executable = Bundle.main.executablePath, plistExecutable() != executable else { return }
        write(executable: executable)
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
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(executable)</string>
                <string>--background</string>
            </array>
            <key>RunAtLoad</key><true/>
            <key>ProcessType</key><string>Interactive</string>
        </dict>
        </plist>

        """
        try? plist.write(toFile: path, atomically: true, encoding: .utf8)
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
