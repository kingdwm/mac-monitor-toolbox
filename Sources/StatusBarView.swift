import AppKit

// MARK: - 菜单栏里自己画的那一块

/// 菜单栏里的一格读数
struct StatusPart: Equatable {
    /// 同一组的读数挨在一起，不同组之间画一条细分隔线
    enum Group { case power, frequency, temperature, system, battery, memory, network }

    let label: String
    let value: String
    let color: NSColor
    let group: Group
}

/// 功率小曲线的一个点，单位 W
struct SparkPoint: Equatable {
    var cpu: Double
    var gpu: Double
}

/// 烤机时图标外圈的进度环和旁边的计时
struct StressBadge: Equatable {
    /// 已经烤了的占比；一直烤（手动停止）时为 nil，这时进度环一明一暗地闪
    var progress: Double?
    var text: String
}

/// 菜单栏这一刻要显示的全部内容，每秒由 StatusBarController 算好交过来
struct StatusBarContent: Equatable {
    var parts: [StatusPart] = []
    var iconSymbol: String = StatusIconStyle.bolt.symbolName
    var prefix: String = ""
    var iconColor: NSColor = .tertiaryLabelColor
    var sparkline: [SparkPoint] = []
    var showsSparkline = false
    /// 菜单栏放不下或用户开启紧凑模式时省掉各格的标签，只留读数
    var showsLabels = true
    var stress: StressBadge? = nil
    /// 读数的文字版，给读屏软件用
    var summary = "PowerBar"
}

/// 菜单栏那一块：按负载变色的小图标、各项读数、分组之间的细分隔线、末尾的功率小曲线。
/// 直接用 AppKit 画而不用 SwiftUI：它常驻菜单栏、每秒重画一次，开销要压到最低。
final class StatusBarCanvas: NSView {
    static let height = NSStatusBar.system.thickness
    /// 功率小曲线画最近多少秒
    static let sparkSeconds = 60

    private enum Layout {
        static let leading: CGFloat = 7
        static let icon: CGFloat = 14
        static let iconGap: CGFloat = 7
        static let partGap: CGFloat = 10
        static let labelGap: CGFloat = 3
        static let separator: CGFloat = 7
        static let sparkWidth: CGFloat = 44
        static let sparkHeight: CGFloat = 15
        static let trailing: CGFloat = 8
        static let badgeGap: CGFloat = 6
    }

    /// 左键点一下（面板开着就关掉，没开就打开）
    var onClick: (() -> Void)?
    /// 右键弹出菜单
    var onRightClick: (() -> Void)?

    /// 面板或菜单开着时的按下高亮
    var highlighted = false {
        didSet { if oldValue != highlighted { needsDisplay = true } }
    }

    /// 内容一共多宽；状态栏项的长度跟着它调
    private(set) var width: CGFloat = 0
    /// 读数的文字版，给读屏软件用
    private(set) var summary = "PowerBar"

    private let labelFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    private let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    private let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)

    private struct Row {
        let label: String
        let valueText: String
        let valueLine: CTLine
        let labelX: CGFloat
        let valueX: CGFloat
        let separatorX: CGFloat?
    }

    /// 静态标签的宽度与 CTLine 缓存（深浅外观变化时重建），避免每秒为不变的标签分配字符串和排版
    private var labelWidths: [String: CGFloat] = [:]
    private var labelLinesNormal: [String: CTLine] = [:]
    private var labelLinesWhite: [String: CTLine] = [:]

    private var lastContent: StatusBarContent?
    private var rows: [Row] = []
    private var iconSymbol = StatusIconStyle.bolt.symbolName
    private var prefixText = ""
    private var prefixLine: CTLine?
    private var prefixX: CGFloat = 0
    private var sparkline: [SparkPoint] = []
    private var showsSparkline = false
    private var showsLabels = true
    private var iconColor = NSColor.tertiaryLabelColor
    private var stress: StressBadge?
    private var iconRect = CGRect.zero
    private var badgeLine: CTLine?
    private var badgeRect = CGRect.zero
    private var sparkRect = CGRect.zero
    private var pulseTimer: Timer?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: Self.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("左键打开快捷面板，右键打开菜单")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        pulseTimer?.invalidate()
    }

    override var isOpaque: Bool { false }

    /// 别的程序在前台时，点一下就响应（系统自己的菜单栏项也是这样）
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        onRightClick?()
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // 外观切换时清空动态颜色标签缓存，让下次重绘按新外观解析 secondaryLabelColor
        labelLinesNormal.removeAll(keepingCapacity: true)
        needsDisplay = true
    }

    // MARK: - 每秒更新内容

    /// 把要显示的东西交过来。返回内容宽度有没有变
    @discardableResult
    func update(_ content: StatusBarContent) -> Bool {
        if let last = lastContent, last == content {
            return false
        }
        lastContent = content
        let oldWidth = width
        let parts = content.parts
        let stress = content.stress
        let showsSparkline = content.showsSparkline
        iconSymbol = content.iconSymbol
        prefixText = content.prefix
        iconColor = content.iconColor
        sparkline = content.sparkline
        self.showsSparkline = showsSparkline
        showsLabels = content.showsLabels
        self.stress = stress
        // 读数没变就别去动无障碍标签，免得每秒给读屏软件发一串通知
        if summary != content.summary {
            summary = content.summary
            setAccessibilityLabel(summary)
        }

        var x = Layout.leading
        iconRect = CGRect(x: x, y: (Self.height - Layout.icon) / 2, width: Layout.icon, height: Layout.icon)
        x += Layout.icon + Layout.iconGap

        if !prefixText.isEmpty {
            let line = CTLineCreateWithAttributedString(attributed(prefixText, font: valueFont, color: .labelColor))
            prefixLine = line
            prefixX = x
            x += CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + Layout.iconGap
        } else {
            prefixLine = nil
            prefixX = 0
        }

        rows.removeAll(keepingCapacity: true)
        var previousGroup: StatusPart.Group?
        for part in parts {
            var separatorX: CGFloat?
            if let previous = previousGroup, previous != part.group {
                separatorX = x + Layout.separator / 2
                x += Layout.separator
            }
            let labelX = x
            if showsLabels {
                let labelWidth = labelWidths[part.label] ?? {
                    let line = CTLineCreateWithAttributedString(attributed(part.label, font: labelFont, color: .secondaryLabelColor))
                    let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                    labelWidths[part.label] = w
                    return w
                }()
                x += labelWidth + Layout.labelGap
            }
            let valueLine = CTLineCreateWithAttributedString(attributed(part.value, font: valueFont, color: part.color))
            let valueWidth = CGFloat(CTLineGetTypographicBounds(valueLine, nil, nil, nil))
            let valueX = x
            x += valueWidth + Layout.partGap
            rows.append(Row(label: part.label, valueText: part.value, valueLine: valueLine,
                            labelX: labelX, valueX: valueX, separatorX: separatorX))
            previousGroup = part.group
        }
        // 后面还有计时或小曲线时，和最后一格读数之间留一格的间距
        if !parts.isEmpty, stress == nil, !showsSparkline { x -= Layout.partGap }

        if let stress {
            let line = CTLineCreateWithAttributedString(attributed(stress.text, font: badgeFont, color: .systemRed))
            badgeLine = line
            let badgeW = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            badgeRect = CGRect(x: x + Layout.badgeGap, y: 0, width: badgeW, height: Self.height)
            x = badgeRect.maxX + Layout.partGap
        } else {
            badgeLine = nil
            badgeRect = .zero
        }

        if showsSparkline {
            sparkRect = CGRect(x: x, y: (Self.height - Layout.sparkHeight) / 2,
                               width: Layout.sparkWidth, height: Layout.sparkHeight)
            x = sparkRect.maxX + Layout.trailing
        } else {
            sparkRect = .zero
            x += Layout.trailing
        }
        width = ceil(x)
        needsDisplay = true
        syncPulseTimer()
        return oldWidth != width
    }

    private func attributed(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }

    private func cachedLabelLine(_ label: String, white: Bool) -> CTLine {
        if white {
            if let line = labelLinesWhite[label] { return line }
            let line = CTLineCreateWithAttributedString(attributed(label, font: labelFont, color: .white))
            labelLinesWhite[label] = line
            return line
        } else {
            if let line = labelLinesNormal[label] { return line }
            let line = CTLineCreateWithAttributedString(attributed(label, font: labelFont, color: .secondaryLabelColor))
            labelLinesNormal[label] = line
            return line
        }
    }

    /// 一直烤（手动停止）时进度环一明一暗地闪，要靠定时器重画；其余时候每秒跟着读数重画一次就够
    private func syncPulseTimer() {
        if stress != nil, stress?.progress == nil {
            guard pulseTimer == nil else { return }
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.needsDisplay = true }
            RunLoop.main.add(timer, forMode: .common)
            pulseTimer = timer
        } else if let timer = pulseTimer {
            timer.invalidate()
            pulseTimer = nil
        }
    }

    // MARK: - 绘制

    /// 读数的基线（从底边算起）。标签和数值两种字号都对齐到它
    private var baseline: CGFloat {
        let lineHeight = valueFont.ascender - valueFont.descender
        return (Self.height - lineHeight) / 2 - valueFont.descender
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if highlighted {
            let capsule = bounds.insetBy(dx: 1, dy: 3)
            (dark ? NSColor.white.withAlphaComponent(0.28) : NSColor.black.withAlphaComponent(0.22)).setFill()
            NSBezierPath(roundedRect: capsule, xRadius: 6, yRadius: 6).fill()
        }
        drawIcon(dark: dark)

        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // 深色外观下不做字体平滑，浅色的字描了边反而发糊
        context.setShouldSmoothFonts(!dark)

        // 浅色外观下按下时底色是深的，字换成白色才看得清
        let whiteText = highlighted && !dark
        let base = baseline
        if let prefixLine {
            if whiteText {
                TextLine.draw(attributed(prefixText, font: valueFont, color: .white), at: prefixX, baseline: base)
            } else {
                TextLine.drawLine(prefixLine, at: prefixX, baseline: base, in: context)
            }
        }
        for row in rows {
            if let x = row.separatorX {
                NSColor.separatorColor.setFill()
                NSRect(x: x, y: (Self.height - 12) / 2, width: 1, height: 12).fill()
            }
            if showsLabels {
                TextLine.drawLine(cachedLabelLine(row.label, white: whiteText), at: row.labelX, baseline: base, in: context)
            }
            if whiteText {
                TextLine.draw(attributed(row.valueText, font: valueFont, color: .white), at: row.valueX, baseline: base)
            } else {
                TextLine.drawLine(row.valueLine, at: row.valueX, baseline: base, in: context)
            }
        }
        if let badgeLine {
            TextLine.drawLine(badgeLine, at: badgeRect.minX, baseline: base, in: context)
        }
        if showsSparkline {
            Sparkline.draw(sparkline, in: sparkRect)
        }
    }

    /// 按 SF Symbol 名缓存图标，避免每秒重新查图
    private static var symbolCache: [String: NSImage] = [:]

    private static func iconImage(named name: String) -> NSImage? {
        if let cached = symbolCache[name] { return cached }
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)) else { return nil }
        symbolCache[name] = image
        return image
    }

    /// 左边的小图标：颜色跟着芯片负载走；烤机时外面加一圈进度环
    private func drawIcon(dark: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let color = highlighted && !dark ? NSColor.white : iconColor
        if let symbol = Self.iconImage(named: iconSymbol) ?? Self.iconImage(named: StatusIconStyle.bolt.symbolName) {
            // 按原图的宽高比放进图标框，居中
            let scale = min(Layout.icon / max(symbol.size.width, 1), Layout.icon / max(symbol.size.height, 1))
            let size = CGSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
            let rect = CGRect(x: iconRect.midX - size.width / 2, y: iconRect.midY - size.height / 2, width: size.width, height: size.height)
            // 先把符号画进一层透明的图层，再在这层里盖上颜色：只有符号不透明的地方被上色，背景不受影响
            context.saveGState()
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            symbol.draw(in: rect)
            color.set()
            rect.fill(using: .sourceIn)
            context.endTransparencyLayer()
            context.restoreGState()
        }

        guard let stress else { return }
        let radius = Layout.icon / 2 + 3
        let center = CGPoint(x: iconRect.midX, y: iconRect.midY)
        context.setLineWidth(1.5)
        context.setLineCap(.round)
        context.setStrokeColor(NSColor.white.withAlphaComponent(dark ? 0.2 : 0.14).cgColor)
        context.addArc(center: center, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
        context.strokePath()
        let phase = Date().timeIntervalSinceReferenceDate * 2 * .pi / 1.5
        let alpha = stress.progress == nil ? 0.35 + 0.65 * (0.5 + 0.5 * sin(phase)) : 1
        context.setStrokeColor(NSColor.systemRed.withAlphaComponent(alpha).cgColor)
        // 从正上方开始顺时针走
        if let progress = stress.progress {
            context.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi * progress, clockwise: true)
        } else {
            context.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: -.pi * 3 / 2, clockwise: true)
        }
        context.strokePath()
    }
}

/// 把一行字画在指定的基线上（基线从底边算起）。用 Core Text：给的点就是基线的起点，
/// 不像 draw(at:) 那样点的含义跟着坐标系翻不翻转变
enum TextLine {
    static func draw(_ string: NSAttributedString, at x: CGFloat, baseline: CGFloat) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawLine(CTLineCreateWithAttributedString(string), at: x, baseline: baseline, in: context)
    }

    static func drawLine(_ line: CTLine, at x: CGFloat, baseline: CGFloat, in context: CGContext) {
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

/// CPU（橙）/ GPU（绿）两条功率小曲线，线下面铺一层渐变，末端带一个亮点。
/// 菜单栏和右键菜单顶上共用。调用前先把坐标系准备成原点在左下角。
enum Sparkline {
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()

    static func draw(_ points: [SparkPoint], in rect: NSRect, lineWidth: CGFloat = 1.2) {
        guard let context = NSGraphicsContext.current?.cgContext, rect.width > 2, rect.height > 2 else { return }
        let top = max(8, points.map(\.cpu).max() ?? 0, points.map(\.gpu).max() ?? 0)
        let inner = rect.insetBy(dx: lineWidth + 0.5, dy: lineWidth + 0.5)
        func position(_ index: Int, _ value: Double) -> CGPoint {
            CGPoint(x: points.count > 1 ? inner.minX + inner.width * CGFloat(index) / CGFloat(points.count - 1) : inner.midX,
                    y: inner.minY + inner.height * CGFloat(value / top))
        }
        func line(_ values: [Double]) -> CGPath {
            let path = CGMutablePath()
            guard let first = values.first else { return path }
            path.move(to: position(0, first))
            for (index, value) in values.enumerated().dropFirst() {
                path.addLine(to: position(index, value))
            }
            return path
        }
        for (values, color) in [(points.map(\.cpu), NSColor.systemOrange), (points.map(\.gpu), NSColor.systemGreen)] where !values.isEmpty {
            let stroke = line(values)
            // 曲线下面的渐变
            if let area = stroke.mutableCopy() {
                area.addLine(to: CGPoint(x: inner.maxX, y: inner.minY))
                area.addLine(to: CGPoint(x: inner.minX, y: inner.minY))
                area.closeSubpath()
                context.saveGState()
                context.addPath(area)
                context.clip()
                if let gradient = CGGradient(colorsSpace: colorSpace,
                                             colors: [color.withAlphaComponent(0.32).cgColor, color.withAlphaComponent(0).cgColor] as CFArray,
                                             locations: [0, 1]) {
                    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
                }
                context.restoreGState()
            }
            context.addPath(stroke)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.strokePath()
            // 末端的小圆点
            if let last = values.last {
                context.setFillColor(color.cgColor)
                context.addArc(center: position(values.count - 1, last), radius: lineWidth + 0.3, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
                context.fillPath()
            }
        }
    }
}

/// 右键菜单顶上的实时读数。菜单开着的时候每秒刷新：定时器挂在 common 模式上，菜单跟踪期间才会触发。
final class MenuHeaderView: NSView {
    static let size = NSSize(width: 288, height: 118)
    private let model: MonitorModel
    private var timer: Timer?
    private let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
    private let labelFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    private let noteFont = NSFont.systemFont(ofSize: 11)

    init(model: MonitorModel) {
        self.model = model
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        stop()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stop()
        } else {
            start()
        }
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.needsDisplay = true }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let fresh = model.powerFresh
        let inset = bounds.insetBy(dx: 14, dy: 11)
        let valueBaseline = inset.maxY - 15 - valueFont.ascender

        // 第 3 列优先展示整机功率；没有整机功率传感器的笔记本展示充电/电源功率
        let thirdColumn: (String, String, NSColor)
        if let sys = model.systemPower {
            thirdColumn = ("整机", Fmt.watts(Int((sys * 1000).rounded())), .systemPurple)
        } else if let batt = model.battery {
            let text = batt.isExternalConnected
                ? (batt.inputPower.map { Fmt.watts(Int(($0 * 1000).rounded())) } ?? "—")
                : (batt.batteryPower.map(Fmt.signedWatts) ?? "—")
            let color: NSColor = batt.isCharging ? .systemGreen : (batt.isExternalConnected ? .systemTeal : .systemOrange)
            thirdColumn = (batt.menuBarLabel, text, color)
        } else {
            thirdColumn = ("整机", "—", .systemPurple)
        }

        let columns: [(String, String, NSColor)] = [
            ("CPU", fresh ? Fmt.watts(model.power?.cpuMW ?? 0) : "—", .systemOrange),
            ("GPU", fresh ? Fmt.watts(model.power?.gpuMW ?? 0) : "—", .systemGreen),
            thirdColumn,
        ]
        for (index, column) in columns.enumerated() {
            let x = inset.minX + CGFloat(index) * inset.width / CGFloat(columns.count)
            draw(column.0, font: labelFont, color: .secondaryLabelColor, at: x, baseline: inset.maxY - labelFont.ascender)
            draw(column.1, font: valueFont, color: column.2, at: x, baseline: valueBaseline)
        }

        let cpu = model.cpuHistory.suffix(StatusBarCanvas.sparkSeconds)
        let gpu = model.gpuHistory.suffix(StatusBarCanvas.sparkSeconds)
        let chart = NSRect(x: inset.minX, y: inset.minY + 17, width: inset.width,
                           height: inset.maxY - 36 - (inset.minY + 17))
        Sparkline.draw(zip(cpu, gpu).map { SparkPoint(cpu: $0.value, gpu: $1.value) }, in: chart, lineWidth: 1.4)

        let chargeNote: String? = model.battery.map { batt in
            if batt.isExternalConnected, let w = batt.inputPower {
                return "\(batt.menuBarLabel) \(Fmt.wattsShort(Int((w * 1000).rounded())))·\(batt.percentage)%"
            }
            if let w = batt.batteryPower {
                return "\(batt.menuBarLabel) \(Fmt.signedWattsShort(w))·\(batt.percentage)%"
            }
            return "电量 \(batt.percentage)%"
        }
        let candidates = [model.stressRunning ? "烤机 " + Fmt.clock(model.stressElapsed) : nil,
                          chargeNote,
                          model.cpuTemp.map { "CPU " + Fmt.tempShort($0) },
                          model.gpuTemp.map { "GPU " + Fmt.tempShort($0) },
                          "内存 " + Fmt.bytesShort(model.mem.used),
                          "↓" + Fmt.rateShort(model.netIn)].compactMap { $0 }
        // 按宽度逐项拼接，放不下就停止，避免最右侧被裁切
        var fitted: [String] = []
        for item in candidates {
            let trial = (fitted + [item]).joined(separator: "  ")
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: trial, attributes: [.font: noteFont]))
            if fitted.isEmpty || CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) <= inset.width {
                fitted.append(item)
            } else {
                break
            }
        }
        draw(fitted.joined(separator: "  "), font: noteFont, color: .secondaryLabelColor, at: inset.minX, baseline: inset.minY + 2)
    }

    private func draw(_ text: String, font: NSFont, color: NSColor, at x: CGFloat, baseline: CGFloat) {
        TextLine.draw(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]), at: x, baseline: baseline)
    }
}
