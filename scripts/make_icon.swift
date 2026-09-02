// iMac 应用图标生成器：深色渐变底 + 刘海剪影 + 底部功能条 → iconset → icns
import AppKit

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// macOS 图标画板：824×824 居中，圆角约 185
let board = CGRect(x: 100, y: 100, width: 824, height: 824)
let radius: CGFloat = 185

// 背景圆角矩形：垂直渐变（石墨深灰）
ctx.saveGState()
let path = NSBezierPath(roundedRect: board, xRadius: radius, yRadius: radius)
path.addClip()
let bg = NSGradient(colors: [NSColor(calibratedRed: 0.16, green: 0.17, blue: 0.20, alpha: 1),
                             NSColor(calibratedRed: 0.05, green: 0.055, blue: 0.07, alpha: 1)])!
bg.draw(in: path, angle: -90)

// 顶部微妙高光
let hl = NSGradient(colors: [NSColor.white.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0.0)])!
hl.draw(in: NSBezierPath(rect: CGRect(x: board.minX, y: board.midY, width: board.width, height: board.height/2)),
        angle: -90)

// 刘海剪影（灵动岛意象）：居中偏上、底部两角大圆角
let notchW: CGFloat = 320, notchH: CGFloat = 132
let notchX = board.midX - notchW/2
let notchY = board.maxY - 218
let notchTop = notchY + notchH
let notch = NSBezierPath()
notch.move(to: NSPoint(x: notchX, y: notchTop))
notch.line(to: NSPoint(x: notchX + notchW, y: notchTop))
notch.line(to: NSPoint(x: notchX + notchW, y: notchY + 56))
notch.curve(to: NSPoint(x: notchX + notchW - 56, y: notchY),
            controlPoint1: NSPoint(x: notchX + notchW, y: notchY + 24),
            controlPoint2: NSPoint(x: notchX + notchW - 24, y: notchY))
notch.line(to: NSPoint(x: notchX + 56, y: notchY))
notch.curve(to: NSPoint(x: notchX, y: notchY + 56),
            controlPoint1: NSPoint(x: notchX + 24, y: notchY),
            controlPoint2: NSPoint(x: notchX, y: notchY + 24))
notch.close()
let notchGrad = NSGradient(colors: [NSColor(calibratedWhite: 0.97, alpha: 1),
                                    NSColor(calibratedWhite: 0.82, alpha: 1)])!
notchGrad.draw(in: notch, angle: -90)

// 刘海内"摄像头"点
let camR: CGFloat = 13
let cam = NSBezierPath(roundedRect: CGRect(x: board.midX + 62, y: notchY + notchH/2 - camR, width: camR*2, height: camR*2),
                       xRadius: camR, yRadius: camR)
NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.13, alpha: 1).setFill()
cam.fill()

// 底部功能条：三枚彩色胶囊（呼应监控/清理/剪贴板）
let barY = board.minY + 210
let barH: CGFloat = 56
let capsules: [(CGFloat, NSColor)] = [(150, NSColor(calibratedRed: 0.20, green: 0.62, blue: 1.00, alpha: 1)),
                                      (96,  NSColor(calibratedRed: 0.35, green: 0.85, blue: 0.72, alpha: 1)),
                                      (56,  NSColor(calibratedWhite: 0.55, alpha: 1))]
var cx = board.midX - (150 + 96 + 56 + 28*2)/2
for (w, color) in capsules {
    let r = NSBezierPath(roundedRect: CGRect(x: cx, y: barY, width: w, height: barH), xRadius: barH/2, yRadius: barH/2)
    color.setFill()
    r.fill()
    cx += w + 28
}
ctx.restoreGState()
NSGraphicsContext.restoreGraphicsState()

// 输出 iconset
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
let scales: [(String, Int)] = [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
                               ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256),
                               ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)]
for (name, px) in scales {
    let small = NSImage(size: NSSize(width: px, height: px), flipped: false) { _ in
        NSGraphicsContext.current?.cgContext.draw(rep.cgImage!, in: CGRect(x: 0, y: 0, width: px, height: px))
        return true
    }
    let tiff = small.tiffRepresentation!
    let out = NSBitmapImageRep(data: tiff)!
    let png = out.representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
}
print("iconset 已生成: \(outDir)")
