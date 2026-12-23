import AppKit
import Foundation

// 入口。
// `--once [秒]`：命令行打印一次各项读数后退出
// `--release [all|purge|compact]`：执行一次内存释放并打印前后数据
// `--stress [秒]`：烤机若干秒（CPU + GPU 跑满），每秒打印功率
// `--smc`：列出 SMC 里所有温度键、风扇转速和整机功率的当前值
// `--doctor`：守护进程诊断——换了一台 Mac 装上以后没有数据时，用它查是哪一步没通
// `--render <png> [秒]`：后台采集若干秒后把主窗口、面板、悬浮窗渲染成图片后退出（调试用，不显示窗口）
// `--background`：启动但不打开主窗口（开机自启用）
// 都不带：启动应用并打开主窗口
let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--once") {
    let seconds = index + 1 < arguments.count ? (Double(arguments[index + 1]) ?? 1) : 1
    CLI.printOnce(seconds: seconds)
    exit(0)
}
if let index = arguments.firstIndex(of: "--release") {
    CLI.release(mode: index + 1 < arguments.count ? arguments[index + 1] : "all")
}
// `--stress [秒]`：烤机若干秒（CPU + GPU 跑满），每秒打印功率
if let index = arguments.firstIndex(of: "--stress") {
    CLI.stress(seconds: index + 1 < arguments.count ? (Double(arguments[index + 1]) ?? 10) : 10)
}
if arguments.contains("--smc") {
    CLI.dumpSMC()
}
if arguments.contains("--doctor") {
    CLI.doctor()
}

var renderRequest: AppDelegate.RenderRequest?
if let index = arguments.firstIndex(of: "--render"), index + 1 < arguments.count {
    let seconds = index + 2 < arguments.count ? (Double(arguments[index + 2]) ?? 6) : 6
    renderRequest = AppDelegate.RenderRequest(path: arguments[index + 1], seconds: seconds)
}

let app = NSApplication.shared
let delegate = AppDelegate(launchInBackground: renderRequest != nil || arguments.contains("--background"), renderRequest: renderRequest)
app.delegate = delegate
if renderRequest != nil {
    // 渲染模式不占程序坞
    app.setActivationPolicy(.accessory)
}
app.run()
