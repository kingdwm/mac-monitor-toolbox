import AppKit
import Foundation

// 入口。
// `--version`：打印版本和开发者
// `--once [秒]`：命令行打印一次各项读数后退出
// `--release [all|purge|compact]`：执行一次内存释放并打印前后数据
// `--stress [秒]`：烤机若干秒（CPU + GPU 跑满），每秒打印功率
// `--smc`：列出 SMC 里所有温度键、风扇转速和整机功率的当前值
// `--doctor`：守护进程诊断——换了一台 Mac 装上以后没有数据时，用它查是哪一步没通
// `--check-update`：问 GitHub 上最新的发布版本，打印有没有新版本
// `--install-update [标签]`：下载发布包（默认最新版本，给标签号就用那个版本），校验后替换掉这份 App 并重新打开
// `--render <png> [秒]`：后台采集若干秒后把主窗口、面板、悬浮窗渲染成图片后退出（调试用，不显示窗口）
// `--window-shot <png> [秒]`：后台采集若干秒后把主窗口按真实样子画成一张图后退出（调试用；
//   --render 画不了输入框这类系统控件，README 里主窗口的截图用它）
// `--render-about <png>`：把"关于"面板渲染成图片后退出（调试用）
// `--background`：启动但不打开主窗口（开机自启用）
// 都不带：启动应用并打开主窗口
let arguments = CommandLine.arguments
if arguments.contains("--version") {
    print("PowerBar \(AppInfo.version)（构建 \(AppInfo.build)），开发者 \(AppInfo.author)，\(AppInfo.homepage.absoluteString)")
    exit(0)
}
if arguments.contains("--check-update") {
    CLI.checkUpdate()
}
if let index = arguments.firstIndex(of: "--install-update") {
    CLI.installUpdate(tag: index + 1 < arguments.count ? arguments[index + 1] : nil)
}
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

if let index = arguments.firstIndex(of: "--render-about"), index + 1 < arguments.count {
    AppDelegate.renderAbout(to: arguments[index + 1])
}

var renderRequest: AppDelegate.RenderRequest?
if let index = arguments.firstIndex(of: "--render"), index + 1 < arguments.count {
    let seconds = index + 2 < arguments.count ? (Double(arguments[index + 2]) ?? 6) : 6
    renderRequest = AppDelegate.RenderRequest(path: arguments[index + 1], seconds: seconds)
}
var windowShot: AppDelegate.RenderRequest?
if let index = arguments.firstIndex(of: "--window-shot"), index + 1 < arguments.count {
    let seconds = index + 2 < arguments.count ? (Double(arguments[index + 2]) ?? 8) : 8
    windowShot = AppDelegate.RenderRequest(path: arguments[index + 1], seconds: seconds)
}

let app = NSApplication.shared
let delegate = AppDelegate(launchInBackground: renderRequest != nil || windowShot != nil || arguments.contains("--background"),
                           renderRequest: renderRequest, windowShot: windowShot)
app.delegate = delegate
if renderRequest != nil || windowShot != nil {
    // 画图的模式不占程序坞
    app.setActivationPolicy(.accessory)
}
app.run()
