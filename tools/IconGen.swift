import AppKit

// 生成 App 图标（iconset 里的各个尺寸 PNG）。用法：swift IconGen.swift <输出目录>
// 图案：深色渐变圆角方块 + 三根柱子（CPU / GPU / 内存）+ 右上角一个闪电。
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let specs: [(points: Int, scale: Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]

func render(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

    // macOS 图标规范：圆角方块占画布的 824/1024，四周留白
    let inset = size * 100 / 1024
    let body = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = body.width * 0.2237
    let shape = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
    NSGradient(colors: [NSColor(srgbRed: 0.10, green: 0.13, blue: 0.29, alpha: 1),
                        NSColor(srgbRed: 0.33, green: 0.13, blue: 0.52, alpha: 1)])!
        .draw(in: shape, angle: -90)

    let bars: [(CGFloat, NSColor)] = [
        (0.34, NSColor(srgbRed: 1.00, green: 0.58, blue: 0.17, alpha: 1)),
        (0.60, NSColor(srgbRed: 0.36, green: 0.80, blue: 0.45, alpha: 1)),
        (0.46, NSColor(srgbRed: 0.35, green: 0.62, blue: 0.96, alpha: 1)),
    ]
    let barWidth = body.width * 0.14
    let gap = body.width * 0.065
    var x = body.minX + body.width * 0.17
    for (ratio, color) in bars {
        let bar = NSBezierPath(roundedRect: NSRect(x: x, y: body.minY + body.height * 0.15, width: barWidth, height: body.height * ratio),
                               xRadius: barWidth / 2, yRadius: barWidth / 2)
        color.setFill()
        bar.fill()
        x += barWidth + gap
    }

    if let symbol = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil),
       let configured = symbol.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: body.width * 0.26, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))) {
        configured.draw(in: NSRect(x: body.maxX - body.width * 0.37, y: body.maxY - body.height * 0.40,
                                   width: body.width * 0.26, height: body.height * 0.34))
    }

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for (points, scale) in specs {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try! render(pixels: points * scale).write(to: output.appendingPathComponent(name))
}
print("图标已生成到 \(output.path)")
