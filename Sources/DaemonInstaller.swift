import AppKit
import Foundation

/// 把功率守护进程装进系统：弹出系统管理员密码框，以 root 运行 App 包内自带的安装脚本。
enum DaemonInstaller {
    enum Result {
        case success
        case cancelled
        case failure(String)
    }

    static func install(completion: @escaping (Result) -> Void) {
        guard let url = Bundle.main.url(forResource: "install-daemon", withExtension: nil, subdirectory: "daemon") else {
            completion(.failure("App 包里找不到安装脚本"))
            return
        }
        // AppleScript 字符串：do shell script "/bin/sh '<路径>'" with administrator privileges
        let shell = "/bin/sh '\(url.path.replacingOccurrences(of: "'", with: "'\\''"))'"
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with administrator privileges"

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source]
            let errorPipe = Pipe()
            process.standardError = errorPipe
            do {
                try process.run()
            } catch {
                DispatchQueue.main.async { completion(.failure("\(error)")) }
                return
            }
            process.waitUntilExit()
            let output = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                switch process.terminationStatus {
                case 0:
                    completion(.success)
                case 1 where output.contains("-128"):
                    completion(.cancelled)
                default:
                    // 脚本把经过都记在 install.log 里，失败的原因多半在那儿的最后几行，一起带上
                    let log = installLogTail
                    let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
                    completion(.failure(log.isEmpty ? text : text + "\n" + log))
                }
            }
        }
    }

    /// 最近一次安装的最后几行日志（守护进程以 root 写在 /usr/local/var/powerbar/install.log，所有用户可读）
    static var installLogTail: String {
        guard let text = try? String(contentsOfFile: "/usr/local/var/powerbar/install.log", encoding: .utf8) else { return "" }
        return text.split(separator: "\n").suffix(5).joined(separator: "\n")
    }
}
