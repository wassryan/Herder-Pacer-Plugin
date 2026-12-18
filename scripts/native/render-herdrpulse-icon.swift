import AppKit

// 生成 iconutil 使用的全套尺寸。用 H 的横笔画出任务脉冲。
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
func color(_ rgb: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = points * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.current = context
        let factor = CGFloat(side) / 1024
        context.cgContext.scaleBy(x: factor, y: factor)
        let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                                xRadius: 192, yRadius: 192)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = 22 * factor
        shadow.shadowOffset = NSSize(width: 0, height: -12 * factor)
        shadow.set()
        color(0x111641).setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors: [color(0x4937c9), color(0x1a225b), color(0x062438)])!.draw(in: tile, angle: 52)
        NSColor.white.withAlphaComponent(0.2).setStroke()
        tile.lineWidth = 4
        tile.stroke()
        let rails = NSBezierPath()
        for x in [CGFloat(304), CGFloat(720)] {
            rails.move(to: NSPoint(x: x, y: 295))
            rails.line(to: NSPoint(x: x, y: 729))
        }
        rails.lineCapStyle = .round
        rails.lineWidth = 104
        NSColor.white.setStroke()
        rails.stroke()
        let wave = NSBezierPath()
        wave.move(to: NSPoint(x: 304, y: 512))
        for (x, y) in [(412,512), (476,646), (551,378), (614,512), (720,512)] {
            wave.line(to: NSPoint(x: x, y: y))
        }
        wave.lineJoinStyle = .round
        wave.lineCapStyle = .round
        wave.lineWidth = side < 64 ? 76 : 62
        color(0x43f2d1).setStroke()
        wave.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        let path = folder.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        try image.representation(using: .png, properties: [:])!.write(to: path)
    }
}
