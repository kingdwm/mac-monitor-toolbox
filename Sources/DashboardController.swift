import AppKit
import SwiftUI

/// 主窗口（桌面 UI）。
final class DashboardController: NSObject, NSWindowDelegate {
    private static let frameName = "pb.dashboard"
    private let model: MonitorModel
    private let settings: SettingsStore
    private var window: NSWindow?
    private var debugObservers: [NSObjectProtocol] = []
    private var observingDetails = false

    init(model: MonitorModel, settings: SettingsStore) {
        self.model = model
        self.settings = settings
        super.init()
    }

    deinit {
        if observingDetails {
            observingDetails = false
            model.endDetailObservation()
        }
        removeDebugObservers()
    }

    private func removeDebugObservers() {
        debugObservers.forEach { NotificationCenter.default.removeObserver($0) }
        debugObservers.removeAll()
    }

    var isVisible: Bool { window?.isVisible ?? false }
    /// 是不是当前窗口；AppDelegate 用它决定 ⌘Q、⌘H 要不要响应
    var isKey: Bool { window?.isKeyWindow ?? false }
    /// 打开窗口之前，前台是哪个 App；关掉窗口后把前台还给它
    var appToRestore: NSRunningApplication?

    /// 内容区大小（调试用）
    var contentSize: NSSize { window?.contentView?.frame.size ?? .zero }

    func show() {
        if window == nil { window = makeWindow() }
        if !observingDetails {
            observingDetails = true
            model.beginDetailObservation()
        }
        if appToRestore == nil,
           let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            appToRestore = front
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func toggle() {
        if let window = window, window.isVisible {
            window.close()
        } else {
            show()
        }
    }

    func close() {
        window?.close()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "PowerBar"
        window.minSize = NSSize(width: 760, height: 600)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // 不让系统代为恢复这个窗口（位置自己记着），免得上次没正常退出时启动被"要不要恢复窗口"的对话框挡住
        window.isRestorable = false
        window.delegate = self
        let hosting = NSHostingView(rootView: DashboardView(model: model, settings: settings, updater: .shared, theme: .shared))
        // 不让内容的最小/最大/理想尺寸传给窗口层：窗口的最小尺寸上面已经定了，而且内容每秒都在变，
        // 传的话 AppKit 每次都要把整棵内容重新量一遍尺寸，白费 CPU
        hosting.sizingOptions = []
        window.contentView = hosting
        if !window.setFrameUsingName(Self.frameName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameName)
        if ProcessInfo.processInfo.environment["POWERBAR_DEBUG"] != nil { debugVisibility(of: window) }
        return window
    }

    /// 调试：窗口的可见/遮挡状态一变就打印一行（排查主窗口的 CPU 占用随时间变化的原因）
    private func debugVisibility(of window: NSWindow) {
        let format = DateFormatter()
        format.dateFormat = "HH:mm:ss.SSS"
        func log(_ event: String) {
            let state = window.occlusionState
            // 写 stderr：stdout 重定向到文件时是整块缓冲，进程被杀掉时缓冲里的日志会丢
            let text = "\(format.string(from: Date())) 窗口 \(event)：occlusion=\(state.rawValue) visible=\(state.contains(.visible)) " +
                  "isVisible=\(window.isVisible) isKey=\(window.isKeyWindow) onActiveSpace=\(window.isOnActiveSpace) " +
                  "app=\(NSApp.occlusionState.rawValue) active=\(NSApp.isActive)\n"
            FileHandle.standardError.write(text.data(using: .utf8)!)
        }
        let center = NotificationCenter.default
        for (name, event) in [(NSWindow.didChangeOcclusionStateNotification, "occlusion 变化"),
                              (NSWindow.didBecomeKeyNotification, "成为 key"),
                              (NSWindow.didResignKeyNotification, "失去 key"),
                              (NSWindow.didChangeScreenNotification, "换屏幕"),
                              (NSWindow.didExposeNotification, "露出"),
                              (NSWindow.didMiniaturizeNotification, "最小化")] {
            debugObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                if window != nil { log(event) }
            })
        }
        debugObservers.append(center.addObserver(forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak window] _ in
            if window != nil { log("App occlusion 变化") }
        })
        log("创建")
    }

    /// 调试（`--window-shot <png> [秒]`）：另开一个主窗口，按内容的完整高度摆好，画成一张两倍图。
    /// `--render` 的离屏渲染画不了输入框这类系统控件（会变成一块黄色），README 里主窗口的截图用它。
    /// 窗口摆在屏幕外面，不会闪出来；也不记窗口位置，动不到用户自己的窗口大小
    @MainActor
    func windowShot(to path: String) {
        let width: CGFloat = 1000
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 720),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        // 统一按浅色外观出图
        window.appearance = NSAppearance(named: .aqua)
        let hosting = NSHostingView(rootView: DashboardView(model: model, settings: settings, updater: .shared, theme: .shared))
        hosting.sizingOptions = []
        model.beginDetailObservation()
        // 先离屏量一下内容有多高（不指定高度时它答整段内容的高度），窗口按这个高度摆，一屏装得下、不用滚动
        let measure = ImageRenderer(content: DashboardView(model: model, settings: settings, updater: .shared, theme: .shared).frame(width: width))
        measure.proposedSize = ProposedViewSize(width: width, height: nil)
        let height = max(600, measure.nsImage?.size.height ?? 720)
        window.setContentSize(NSSize(width: width, height: height))
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: 0, y: -(height + 600)))
        window.orderFrontRegardless()
        // 再等一会儿：让窗口按新尺寸排好版，也等到下一秒的读数
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            func fail(_ text: String) -> Never {
                FileHandle.standardError.write((text + "\n").data(using: .utf8)!)
                exit(1)
            }
            guard let view = window.contentView else { fail("没找到主窗口的内容") }
            view.layoutSubtreeIfNeeded()
            let size = view.bounds.size
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { fail("建不出位图") }
            bitmap.size = size
            NSGraphicsContext.saveGraphicsState()
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
            NSGraphicsContext.current = context
            // 窗口自己不画背景，这里先垫一层，不然黑字落在透明底上看不见
            NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                NSRect(origin: .zero, size: size).fill()
                view.displayIgnoringOpacity(view.bounds, in: context!)
            }
            NSGraphicsContext.restoreGraphicsState()
            do {
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                print("已截图：\(path)（\(Int(size.width))×\(Int(size.height))）")
                exit(0)
            } catch {
                fail("写入失败：\(error)")
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        // 把前台还给打开窗口之前的那个 App：不然 PowerBar 没有窗口却还留在前台，用户按 ⌘Q 会把它退掉
        if NSApp.isActive, let app = appToRestore, !app.isTerminated {
            StatusBarController.yieldActivation(to: app)
        }
        appToRestore = nil
        if observingDetails {
            observingDetails = false
            model.endDetailObservation()
        }
        // 关掉就把窗口和调试监听器释放掉，避免图表在后台继续每秒重绘或内存泄漏
        DispatchQueue.main.async {
            if self.window?.isVisible != true {
                self.removeDebugObservers()
                self.window = nil
            }
        }
    }
}
