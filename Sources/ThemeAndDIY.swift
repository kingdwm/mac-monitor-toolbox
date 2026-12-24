import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 壁纸与 DIY 枚举定义

enum WallpaperPreset: String, CaseIterable, Identifiable {
    case system
    case aurora
    case sunset
    case cyber
    case jade
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "系统默认"
        case .aurora: return "极光深空"
        case .sunset: return "日落余晖"
        case .cyber: return "赛博霓虹"
        case .jade: return "青岚山雾"
        case .custom: return "自定义图"
        }
    }

    /// 预览色板（用于预设缩略块与背景绘制）
    var previewColors: [Color] {
        switch self {
        case .system: return [Color(nsColor: .windowBackgroundColor), Color(nsColor: .controlBackgroundColor)]
        case .aurora: return [Color(red: 0.05, green: 0.11, blue: 0.22), Color(red: 0.09, green: 0.34, blue: 0.42), Color(red: 0.24, green: 0.16, blue: 0.46)]
        case .sunset: return [Color(red: 0.20, green: 0.09, blue: 0.24), Color(red: 0.62, green: 0.24, blue: 0.32), Color(red: 0.89, green: 0.52, blue: 0.24)]
        case .cyber: return [Color(red: 0.05, green: 0.06, blue: 0.15), Color(red: 0.07, green: 0.38, blue: 0.52), Color(red: 0.52, green: 0.12, blue: 0.46)]
        case .jade: return [Color(red: 0.06, green: 0.16, blue: 0.16), Color(red: 0.12, green: 0.36, blue: 0.34), Color(red: 0.32, green: 0.52, blue: 0.48)]
        case .custom: return [.blue.opacity(0.6), .purple.opacity(0.6)]
        }
    }
}

enum AccentPreset: String, CaseIterable, Identifiable {
    case system, orange, emerald, ocean, teal, violet, rose

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "系统"
        case .orange: return "炽橙"
        case .emerald: return "极光绿"
        case .ocean: return "冰川蓝"
        case .teal: return "碧青"
        case .violet: return "赛博紫"
        case .rose: return "绯红"
        }
    }

    var color: Color {
        switch self {
        case .system: return .accentColor
        case .orange: return .orange
        case .emerald: return .green
        case .ocean: return .blue
        case .teal: return .teal
        case .violet: return .purple
        case .rose: return .pink
        }
    }

    var swatchColor: Color {
        self == .system ? Color(nsColor: .controlAccentColor) : color
    }
}

enum StatusIconStyle: String, CaseIterable, Identifiable {
    case bolt, cpu, gauge, flame, battery, wave

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .bolt: return "bolt.horizontal.fill"
        case .cpu: return "cpu"
        case .gauge: return "gauge.with.dots.needle.67percent"
        case .flame: return "flame.fill"
        case .battery: return "bolt.batteryblock.fill"
        case .wave: return "waveform.path.ecg"
        }
    }

    var title: String {
        switch self {
        case .bolt: return "闪电"
        case .cpu: return "芯片"
        case .gauge: return "仪表"
        case .flame: return "火焰"
        case .battery: return "电池"
        case .wave: return "波形"
        }
    }
}

enum DashboardCardID: String, CaseIterable, Identifiable {
    case power, battery, memory, temp, stress, network

    var id: String { rawValue }

    var title: String {
        switch self {
        case .power: return "功率与频率"
        case .battery: return "充电与电池"
        case .memory: return "内存"
        case .temp: return "温度"
        case .stress: return "烤机"
        case .network: return "网络"
        }
    }
}

enum WallpaperSurface {
    case dashboard, popover, hud
}

// MARK: - 主题、自定义壁纸与 DIY 设置存储

final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()

    private let defaults = UserDefaults.standard

    @Published var wallpaperPreset: WallpaperPreset {
        didSet { defaults.set(wallpaperPreset.rawValue, forKey: "pb.diy.wallpaperPreset") }
    }
    @Published private(set) var wallpaperImage: NSImage?
    @Published private(set) var wallpaperFileName: String?
    @Published var wallpaperBlur: Double {
        didSet { defaults.set(wallpaperBlur, forKey: "pb.diy.wallpaperBlur") }
    }
    @Published var wallpaperDim: Double {
        didSet { defaults.set(wallpaperDim, forKey: "pb.diy.wallpaperDim") }
    }
    @Published var cardOpacity: Double {
        didSet { defaults.set(cardOpacity, forKey: "pb.diy.cardOpacity") }
    }
    @Published var wallpaperOnDashboard: Bool {
        didSet { defaults.set(wallpaperOnDashboard, forKey: "pb.diy.wallpaper.dashboard") }
    }
    @Published var wallpaperOnPopover: Bool {
        didSet { defaults.set(wallpaperOnPopover, forKey: "pb.diy.wallpaper.popover") }
    }
    @Published var wallpaperOnHUD: Bool {
        didSet { defaults.set(wallpaperOnHUD, forKey: "pb.diy.wallpaper.hud") }
    }
    @Published var accentPreset: AccentPreset {
        didSet { defaults.set(accentPreset.rawValue, forKey: "pb.diy.accent") }
    }
    @Published var statusIcon: StatusIconStyle {
        didSet { defaults.set(statusIcon.rawValue, forKey: "pb.diy.statusIcon") }
    }
    @Published var statusPrefix: String {
        didSet {
            let trimmed = String(statusPrefix.prefix(8))
            if trimmed != statusPrefix {
                statusPrefix = trimmed
                return
            }
            defaults.set(trimmed, forKey: "pb.diy.statusPrefix")
        }
    }
    @Published var statusForceCompact: Bool {
        didSet { defaults.set(statusForceCompact, forKey: "pb.diy.statusCompact") }
    }
    @Published var refreshInterval: Double {
        didSet {
            defaults.set(refreshInterval, forKey: "pb.diy.refreshInterval")
            NotificationCenter.default.post(name: Self.refreshPolicyChanged, object: nil)
        }
    }
    @Published var laptopBatterySaver: Bool {
        didSet {
            defaults.set(laptopBatterySaver, forKey: "pb.diy.laptopBatterySaver")
            NotificationCenter.default.post(name: Self.refreshPolicyChanged, object: nil)
        }
    }
    @Published var animationsEnabled: Bool {
        didSet { defaults.set(animationsEnabled, forKey: "pb.diy.animations") }
    }
    @Published var warmTemp: Double {
        didSet { defaults.set(warmTemp, forKey: "pb.diy.warmTemp") }
    }
    @Published var criticalTemp: Double {
        didSet { defaults.set(criticalTemp, forKey: "pb.diy.criticalTemp") }
    }
    @Published var hiddenDashboardCards: Set<String> {
        didSet { defaults.set(Array(hiddenDashboardCards), forKey: "pb.diy.hiddenCards") }
    }

    static let refreshPolicyChanged = Notification.Name("com.damowangking.powerbar.refreshPolicyChanged")

    private static var wallpaperStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("PowerBar", isDirectory: true).appendingPathComponent("wallpaper.jpg")
    }

    init() {
        let d = UserDefaults.standard
        var preset = (d.string(forKey: "pb.diy.wallpaperPreset")).flatMap(WallpaperPreset.init) ?? .system
        self.wallpaperBlur = d.object(forKey: "pb.diy.wallpaperBlur") == nil ? 6.0 : d.double(forKey: "pb.diy.wallpaperBlur")
        self.wallpaperDim = d.object(forKey: "pb.diy.wallpaperDim") == nil ? 0.28 : d.double(forKey: "pb.diy.wallpaperDim")
        self.cardOpacity = d.object(forKey: "pb.diy.cardOpacity") == nil ? 0.78 : d.double(forKey: "pb.diy.cardOpacity")
        self.wallpaperOnDashboard = d.object(forKey: "pb.diy.wallpaper.dashboard") == nil ? true : d.bool(forKey: "pb.diy.wallpaper.dashboard")
        self.wallpaperOnPopover = d.object(forKey: "pb.diy.wallpaper.popover") == nil ? true : d.bool(forKey: "pb.diy.wallpaper.popover")
        self.wallpaperOnHUD = d.object(forKey: "pb.diy.wallpaper.hud") == nil ? false : d.bool(forKey: "pb.diy.wallpaper.hud")
        self.accentPreset = (d.string(forKey: "pb.diy.accent")).flatMap(AccentPreset.init) ?? .system
        self.statusIcon = (d.string(forKey: "pb.diy.statusIcon")).flatMap(StatusIconStyle.init) ?? .bolt
        self.statusPrefix = d.string(forKey: "pb.diy.statusPrefix") ?? ""
        self.statusForceCompact = d.bool(forKey: "pb.diy.statusCompact")
        let savedInterval = d.double(forKey: "pb.diy.refreshInterval")
        self.refreshInterval = [0.5, 1.0, 2.0, 3.0].contains(savedInterval) ? savedInterval : 1.0
        self.laptopBatterySaver = d.object(forKey: "pb.diy.laptopBatterySaver") == nil ? true : d.bool(forKey: "pb.diy.laptopBatterySaver")
        self.animationsEnabled = d.object(forKey: "pb.diy.animations") == nil ? true : d.bool(forKey: "pb.diy.animations")
        let savedWarm = d.double(forKey: "pb.diy.warmTemp")
        let initialWarm = (55...85).contains(savedWarm) ? savedWarm : 70
        self.warmTemp = initialWarm
        let savedCrit = d.double(forKey: "pb.diy.criticalTemp")
        self.criticalTemp = (75...105).contains(savedCrit) ? max(savedCrit, initialWarm + 5) : 90
        self.hiddenDashboardCards = Set(d.stringArray(forKey: "pb.diy.hiddenCards") ?? [])

        // 已保存的自定义壁纸
        var image: NSImage?
        var fileName = d.string(forKey: "pb.diy.wallpaperFileName")
        let url = Self.wallpaperStorageURL
        if FileManager.default.fileExists(atPath: url.path), let saved = NSImage(contentsOf: url) {
            image = saved
        } else if preset == .custom {
            preset = .system
        }

        // 调试/截图支持：POWERBAR_RENDER_THEME=aurora|sunset|cyber|jade|custom:/path/to.jpg
        if let override = ProcessInfo.processInfo.environment["POWERBAR_RENDER_THEME"], !override.isEmpty {
            if override.hasPrefix("custom:") {
                let path = String(override.dropFirst("custom:".count))
                if let img = NSImage(contentsOfFile: path) {
                    image = img
                    fileName = URL(fileURLWithPath: path).lastPathComponent
                    preset = .custom
                }
            } else if let p = WallpaperPreset(rawValue: override) {
                preset = p
            }
        }

        // 这几个属性各只赋一次值：初始化到这一步属性都已经有了值，再赋第二次会触发 didSet，
        // 调试用的壁纸就会被写进用户的设置里
        self.wallpaperPreset = preset
        self.wallpaperImage = image
        self.wallpaperFileName = fileName
    }

    var accentColor: Color { accentPreset.color }
    var shouldAnimate: Bool { animationsEnabled && !Motion.reduced }

    func hasWallpaper(on surface: WallpaperSurface) -> Bool {
        guard wallpaperPreset != .system else { return false }
        if wallpaperPreset == .custom, wallpaperImage == nil { return false }
        switch surface {
        case .dashboard: return wallpaperOnDashboard
        case .popover: return wallpaperOnPopover
        case .hud: return wallpaperOnHUD
        }
    }

    func isCardVisible(_ card: DashboardCardID) -> Bool {
        !hiddenDashboardCards.contains(card.rawValue)
    }

    func setCardVisible(_ card: DashboardCardID, _ visible: Bool) {
        if visible {
            hiddenDashboardCards.remove(card.rawValue)
        } else {
            hiddenDashboardCards.insert(card.rawValue)
        }
    }

    /// 弹出系统文件面板选择自定义壁纸图片；在后台等比缩放到最长边 2560 像素并缓存到 Application Support
    func pickCustomWallpaper() {
        let panel = NSOpenPanel()
        panel.title = "选择 PowerBar 自定义壁纸"
        panel.message = "支持 PNG、JPG、HEIC、WebP 等常见图片格式，会自动优化尺寸以保持流畅。"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }
        importWallpaper(from: selectedURL)
    }

    func importWallpaper(from sourceURL: URL) {
        let fileName = sourceURL.lastPathComponent
        DispatchQueue.global(qos: .userInitiated).async {
            // 解不开图、存不下来都要说出来。以前是悄悄什么都不发生，看着就像"点了没反应"
            guard let scaled = Self.decodeWallpaper(from: sourceURL) else {
                Self.showWallpaperError("打不开“\(fileName)”。换一张 JPG、PNG、HEIC 或 WebP 试试。")
                return
            }
            let destURL = Self.wallpaperStorageURL
            let dir = destURL.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                guard let tiff = scaled.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try jpeg.write(to: destURL, options: .atomic)
            } catch {
                Self.showWallpaperError("这张壁纸存不下来（\(error.localizedDescription)。先用四套预设，或者换一张图试试。")
                return
            }
            DispatchQueue.main.async {
                self.wallpaperImage = scaled
                self.wallpaperFileName = fileName
                self.defaults.set(fileName, forKey: "pb.diy.wallpaperFileName")
                self.wallpaperPreset = .custom
            }
        }
    }

    func clearCustomWallpaper() {
        try? FileManager.default.removeItem(at: Self.wallpaperStorageURL)
        wallpaperImage = nil
        wallpaperFileName = nil
        defaults.removeObject(forKey: "pb.diy.wallpaperFileName")
        if wallpaperPreset == .custom {
            wallpaperPreset = .system
        }
    }

    func resetToDefaults() {
        wallpaperPreset = .system
        wallpaperBlur = 6.0
        wallpaperDim = 0.28
        cardOpacity = 0.78
        wallpaperOnDashboard = true
        wallpaperOnPopover = true
        wallpaperOnHUD = false
        accentPreset = .system
        statusIcon = .bolt
        statusPrefix = ""
        statusForceCompact = false
        refreshInterval = 1.0
        laptopBatterySaver = true
        animationsEnabled = true
        warmTemp = 70
        criticalTemp = 90
        hiddenDashboardCards = []
    }

    /// 解码一张壁纸，最长边压到 maxPixels 像素以内。上限按像素算，不按"点"算：标着 144 dpi 的高清图，
    /// 5120 像素在系统眼里只有 2560"点"，按点算就绕过了上限。让图像引擎在解码时就直接缩好，
    /// 不用先把整张原图读进内存。解不了的图返回 nil
    private static func decodeWallpaper(from url: URL, maxPixels: Int = 2560) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    private static func showWallpaperError(_ text: String) {
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "这张图用不了"
            alert.informativeText = text
            RunLoop.main.perform(inModes: [.common]) { alert.runModal() }
        }
    }
}

// MARK: - 壁纸背景层（GPU 合成，极低 CPU）

struct WallpaperBackdrop: View {
    @ObservedObject var theme: ThemeStore
    let surface: WallpaperSurface
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if theme.hasWallpaper(on: surface) {
            GeometryReader { geo in
                ZStack {
                    wallpaperContent(size: geo.size)
                        .blur(radius: theme.wallpaperBlur)
                        .scaleEffect(theme.wallpaperBlur > 0 ? 1.06 : 1.0)
                    // 压暗层：保证前景玻璃卡片上的字看得清
                    Rectangle()
                        .fill(Color.black.opacity(theme.wallpaperDim))
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func wallpaperContent(size: CGSize) -> some View {
        switch theme.wallpaperPreset {
        case .system:
            Color.clear
        case .custom:
            if let image = theme.wallpaperImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
            } else {
                gradientPreset(.aurora, size: size)
            }
        case .aurora, .sunset, .cyber, .jade:
            gradientPreset(theme.wallpaperPreset, size: size)
        }
    }

    private func gradientPreset(_ preset: WallpaperPreset, size: CGSize) -> some View {
        let colors = preset.previewColors
        let orb1 = colors.count > 1 ? colors[1] : .teal
        let orb2 = colors.last ?? .purple
        return ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(orb1.opacity(0.55))
                .frame(width: max(size.width * 0.65, 260), height: max(size.width * 0.65, 260))
                .blur(radius: 70)
                .offset(x: -size.width * 0.25, y: -size.height * 0.25)
            Circle()
                .fill(orb2.opacity(0.5))
                .frame(width: max(size.width * 0.6, 240), height: max(size.width * 0.6, 240))
                .blur(radius: 80)
                .offset(x: size.width * 0.28, y: size.height * 0.28)
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: - 动态效果组件（Core Animation + 平滑 GPU 插值）

/// 电池电量条：宽度平滑过渡；正在充电且开启动效时叠加 Core Animation 硬件流光（在系统渲染进程运行，几乎不占主线程 CPU）
struct ChargingFlowBar: View {
    let fraction: Double
    let tint: Color
    let isCharging: Bool
    var height: CGFloat = 6
    var animated: Bool = true

    var body: some View {
        let clamped = min(1, max(0, fraction))
        GeometryReader { geometry in
            let fillWidth = max(6, geometry.size.width * CGFloat(clamped))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.09))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.78), tint], startPoint: .leading, endPoint: .trailing))
                    .overlay {
                        if isCharging && animated && !Motion.reduced {
                            ChargingShimmerRepresentable()
                                .clipShape(Capsule())
                        }
                    }
                    .frame(width: fillWidth)
                    .animation(animated && !Motion.reduced ? .easeOut(duration: 0.35) : nil, value: clamped)
            }
        }
        .frame(height: height)
    }
}

private struct ChargingShimmerRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> ChargingShimmerView { ChargingShimmerView() }
    func updateNSView(_ nsView: ChargingShimmerView, context: Context) {}
}

private final class ChargingShimmerView: NSView {
    private let shimmer = CAGradientLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = true
        shimmer.colors = [
            NSColor.white.withAlphaComponent(0).cgColor,
            NSColor.white.withAlphaComponent(0.42).cgColor,
            NSColor.white.withAlphaComponent(0).cgColor,
        ]
        shimmer.startPoint = CGPoint(x: 0, y: 0.5)
        shimmer.endPoint = CGPoint(x: 1, y: 0.5)
        shimmer.locations = [0, 0.5, 1]
        layer?.addSublayer(shimmer)
        startAnimation()
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        let w = max(bounds.width, 40)
        shimmer.frame = CGRect(x: -w * 0.6, y: 0, width: w * 0.6, height: bounds.height)
        startAnimation()
    }

    private func startAnimation() {
        shimmer.removeAnimation(forKey: "chargeFlow")
        let w = max(bounds.width, 40)
        let anim = CABasicAnimation(keyPath: "position.x")
        anim.fromValue = -w * 0.35
        anim.toValue = w * 1.35
        anim.duration = 1.8
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        shimmer.add(anim, forKey: "chargeFlow")
    }
}

/// 卡片悬停时记不记微光（用 ObservableObject 而不是 @State：直接用 swiftc 编译时没有 @State 宏的插件）
private final class GlassHoverState: ObservableObject {
    @Published var isOn = false
}

/// 卡片底面：毛玻璃外观，外加鼠标悬停时的一圈微光
struct GlassCardSurface<Content: View>: View {
    @ObservedObject var theme: ThemeStore
    let surface: WallpaperSurface
    let tint: Color
    var cornerRadius: CGFloat = 12
    @StateObject private var hover = GlassHoverState()
    @ViewBuilder let content: () -> Content

    var body: some View {
        let hasWallpaper = theme.hasWallpaper(on: surface)
        let animate = theme.shouldAnimate
        let hovered = hover.isOn
        content()
            .background {
                if hasWallpaper {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.regularMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor).opacity(theme.cardOpacity * 0.55))
                        )
                } else {
                    let baseFill: Color = surface == .dashboard
                        ? Color(nsColor: .controlBackgroundColor)
                        : Color.primary.opacity(0.045)
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(baseFill)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        hovered && animate
                            ? tint.opacity(hasWallpaper ? 0.45 : 0.28)
                            : Color.primary.opacity(hasWallpaper ? 0.16 : 0.08),
                        lineWidth: hovered && animate ? 1.1 : 1
                    )
            )
            .shadow(color: Color.black.opacity(hasWallpaper ? (hovered && animate ? 0.18 : 0.10) : (hovered && animate ? 0.07 : 0)),
                    radius: hovered && animate ? 10 : 5, x: 0, y: hovered && animate ? 4 : 2)
            .animation(animate ? .easeOut(duration: 0.18) : nil, value: hovered)
            .onHover { hovering in
                // 关了动效就不留悬停微光
                let lit = hovering && animate
                if hover.isOn != lit { hover.isOn = lit }
            }
    }
}

extension View {
    func glassCard(theme: ThemeStore, surface: WallpaperSurface, tint: Color, cornerRadius: CGFloat = 12) -> some View {
        GlassCardSurface(theme: theme, surface: surface, tint: tint, cornerRadius: cornerRadius) { self }
    }
}

// MARK: - DIY 与壁纸自定义设置面板

/// 主窗口里的 DIY 与壁纸工作室
struct DIYCustomizationPanel: View {
    @ObservedObject var theme: ThemeStore
    let hasBattery: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 1. 壁纸预设与自定义图片
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("自定义壁纸").font(.subheadline.weight(.semibold))
                    if let name = theme.wallpaperFileName, theme.wallpaperPreset == .custom {
                        Text("(\(name))").font(.caption2).foregroundColor(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("选择本地图片…") { theme.pickCustomWallpaper() }
                        .buttonStyle(SoftButtonStyle(tint: theme.accentColor))
                    if theme.wallpaperImage != nil {
                        Button("清除图片") { theme.clearCustomWallpaper() }
                            .buttonStyle(SoftButtonStyle())
                    }
                }

                HStack(spacing: 8) {
                    ForEach(WallpaperPreset.allCases) { preset in
                        WallpaperSwatchButton(preset: preset,
                                              selected: theme.wallpaperPreset == preset,
                                              customImage: theme.wallpaperImage,
                                              accent: theme.accentColor) {
                            if preset == .custom && theme.wallpaperImage == nil {
                                theme.pickCustomWallpaper()
                            } else {
                                theme.wallpaperPreset = preset
                            }
                        }
                    }
                }

                if theme.wallpaperPreset != .system {
                    HStack(spacing: 16) {
                        sliderControl("模糊度", value: $theme.wallpaperBlur, range: 0...24, label: "\(Int(theme.wallpaperBlur.rounded()))")
                        sliderControl("遮罩暗度", value: $theme.wallpaperDim, range: 0...0.85, label: "\(Int((theme.wallpaperDim * 100).rounded()))%")
                        sliderControl("卡片不透明", value: $theme.cardOpacity, range: 0.35...0.95, label: "\(Int((theme.cardOpacity * 100).rounded()))%")
                    }
                    HStack(spacing: 16) {
                        Text("应用范围").font(.caption).foregroundColor(.secondary)
                        Toggle("主窗口", isOn: $theme.wallpaperOnDashboard).toggleStyle(.checkbox).controlSize(.small)
                        Toggle("快捷面板", isOn: $theme.wallpaperOnPopover).toggleStyle(.checkbox).controlSize(.small)
                        Toggle("桌面悬浮窗", isOn: $theme.wallpaperOnHUD).toggleStyle(.checkbox).controlSize(.small)
                    }
                    .font(.caption)
                }
            }

            Divider()

            // 2. 主题强调色 + 状态栏图标/前缀 DIY
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("主题强调色").font(.caption).foregroundColor(.secondary)
                    HStack(spacing: 8) {
                        ForEach(AccentPreset.allCases) { preset in
                            Button {
                                theme.accentPreset = preset
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(preset.swatchColor)
                                        .frame(width: 20, height: 20)
                                    if theme.accentPreset == preset {
                                        Circle()
                                            .strokeBorder(Color.white, lineWidth: 2)
                                            .frame(width: 14, height: 14)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .help(preset.title)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("状态栏图标").font(.caption).foregroundColor(.secondary)
                    HStack(spacing: 6) {
                        ForEach(StatusIconStyle.allCases) { style in
                            let selected = theme.statusIcon == style
                            Button {
                                theme.statusIcon = style
                            } label: {
                                Image(systemName: style.symbolName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(selected ? theme.accentColor : .secondary)
                                    .frame(width: 26, height: 22)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(selected ? theme.accentColor.opacity(0.16) : Color.primary.opacity(0.05)))
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(selected ? theme.accentColor.opacity(0.45) : Color.clear))
                            }
                            .buttonStyle(.plain)
                            .help(style.title)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("状态栏自定义前缀 / Emoji").font(.caption).foregroundColor(.secondary)
                    HStack(spacing: 8) {
                        TextField("如 M5 / 🚀", text: $theme.statusPrefix)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(width: 110)
                        Toggle("状态栏紧凑模式（省去标签）", isOn: $theme.statusForceCompact)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                            .font(.caption)
                    }
                }
            }

            Divider()

            // 3. 速度、省电、动态效果与告警阈值 DIY
            HStack(alignment: .center, spacing: 18) {
                HStack(spacing: 8) {
                    Text("刷新间隔").font(.caption).foregroundColor(.secondary)
                    SegmentedTabs(options: [0.5, 1.0, 2.0, 3.0],
                                  title: { $0 == 0.5 ? "0.5s" : "\(Int($0))s" },
                                  selection: $theme.refreshInterval)
                        .frame(width: 180)
                }
                if hasBattery {
                    Toggle("笔记本离电自动省电（2s 刷新）", isOn: $theme.laptopBatterySaver)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .font(.caption)
                        .help("拔掉电源适配器后自动降低采样频率以延长续航，插电立即恢复")
                }
                Toggle("流畅动态效果", isOn: $theme.animationsEnabled)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
                    .help("卡片悬停微光与充电流光。每秒都在变的读数和进度条不受它影响，始终直接刷新")
            }

            HStack(spacing: 18) {
                HStack(spacing: 6) {
                    Text("偏热变橙").font(.caption).foregroundColor(.secondary)
                    Picker("", selection: $theme.warmTemp) {
                        ForEach([60.0, 65.0, 70.0, 75.0, 80.0], id: \.self) { v in
                            Text("\(Int(v)) °C").tag(v)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 78)
                    .onChange(of: theme.warmTemp) { newWarm in
                        if theme.criticalTemp <= newWarm + 5 {
                            theme.criticalTemp = min(100, newWarm + 15)
                        }
                    }
                }
                HStack(spacing: 6) {
                    Text("过热变红").font(.caption).foregroundColor(.secondary)
                    Picker("", selection: $theme.criticalTemp) {
                        ForEach([80.0, 85.0, 90.0, 95.0, 100.0], id: \.self) { v in
                            Text("\(Int(v)) °C").tag(v)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 78)
                    .onChange(of: theme.criticalTemp) { newCrit in
                        if theme.warmTemp >= newCrit - 5 {
                            theme.warmTemp = max(60, newCrit - 15)
                        }
                    }
                }

                Spacer()

                Button("恢复默认外观") { theme.resetToDefaults() }
                    .buttonStyle(SoftButtonStyle())
            }

            // 4. 主窗口卡片自由编排
            HStack(spacing: 12) {
                Text("主窗口卡片").font(.caption).foregroundColor(.secondary)
                ForEach(DashboardCardID.allCases.filter { $0 != .battery || hasBattery }) { card in
                    Toggle(card.title, isOn: Binding(
                        get: { theme.isCardVisible(card) },
                        set: { theme.setCardVisible(card, $0) }
                    ))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
                }
            }
        }
    }

    private func sliderControl(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption2).foregroundColor(.secondary)
                Spacer()
                Text(label).font(.caption2).monospacedDigit().foregroundColor(.secondary)
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct WallpaperSwatchButton: View {
    let preset: WallpaperPreset
    let selected: Bool
    let customImage: NSImage?
    let accent: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    if preset == .custom, let img = customImage {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                    } else {
                        LinearGradient(colors: preset.previewColors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                    if preset == .custom && customImage == nil {
                        Image(systemName: "photo.badge.plus")
                            .font(.callout.weight(.semibold))
                            .foregroundColor(.white)
                    }
                }
                .frame(width: 68, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? accent : Color.primary.opacity(0.15), lineWidth: selected ? 2 : 1)
                )
                Text(preset.title)
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .foregroundColor(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }
}

/// 快捷面板"显示设置"页里的轻量 DIY 与壁纸快选卡片
struct PopoverQuickDIYSection: View {
    @ObservedObject var theme: ThemeStore
    let hasBattery: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(WallpaperPreset.allCases) { preset in
                    let selected = theme.wallpaperPreset == preset
                    Button {
                        if preset == .custom && theme.wallpaperImage == nil {
                            theme.pickCustomWallpaper()
                        } else {
                            theme.wallpaperPreset = preset
                        }
                    } label: {
                        Text(preset == .custom ? "图片" : String(preset.title.prefix(2)))
                            .font(.caption2.weight(selected ? .semibold : .regular))
                            .foregroundColor(selected ? theme.accentColor : .secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(selected ? theme.accentColor.opacity(0.16) : Color.primary.opacity(0.06)))
                            .overlay(Capsule().strokeBorder(selected ? theme.accentColor.opacity(0.4) : Color.clear))
                    }
                    .buttonStyle(.plain)
                    .help(preset.title)
                }
                Spacer(minLength: 2)
                Button("选壁纸…") { theme.pickCustomWallpaper() }
                    .buttonStyle(SoftButtonStyle(tint: theme.accentColor))
                    .controlSize(.small)
            }

            HStack(spacing: 8) {
                Text("强调色").font(.caption2).foregroundColor(.secondary)
                ForEach(AccentPreset.allCases) { preset in
                    Button { theme.accentPreset = preset } label: {
                        ZStack {
                            Circle().fill(preset.swatchColor).frame(width: 15, height: 15)
                            if theme.accentPreset == preset {
                                Circle().strokeBorder(Color.white, lineWidth: 1.5).frame(width: 10, height: 10)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(preset.title)
                }
                Spacer()
                Toggle("紧凑状态栏", isOn: $theme.statusForceCompact)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption2)
            }

            HStack(spacing: 8) {
                Text("刷新").font(.caption2).foregroundColor(.secondary)
                SegmentedTabs(options: [0.5, 1.0, 2.0, 3.0],
                              title: { $0 == 0.5 ? "0.5s" : "\(Int($0))s" },
                              selection: $theme.refreshInterval)
                    .frame(width: 148)
                Spacer()
                if hasBattery {
                    Toggle("离电省电", isOn: $theme.laptopBatterySaver)
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        .font(.caption2)
                }
                Toggle("动效", isOn: $theme.animationsEnabled)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption2)
            }
        }
    }
}
