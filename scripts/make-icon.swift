// 生成 1024×1024 应用图标 PNG：swift scripts/make-icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// macOS 图标网格：约 824pt 圆角方块居中
let inset: CGFloat = 100
let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let shape = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSShadow().apply { s in s.shadowBlurRadius = 30; s.shadowOffset = NSSize(width: 0, height: -12); s.shadowColor = NSColor.black.withAlphaComponent(0.3) }
NSGradient(colors: [NSColor(red: 0.20, green: 0.24, blue: 0.21, alpha: 1),
                    NSColor(red: 0.07, green: 0.09, blue: 0.08, alpha: 1)])!.draw(in: shape, angle: -90)
NSShadow().set()

let green = NSColor(red: 0.73, green: 0.93, blue: 0.55, alpha: 1)
// 两张错位的卡片
func card(_ r: NSRect, _ color: NSColor, _ label: String) {
    let p = NSBezierPath(roundedRect: r, xRadius: 46, yRadius: 46)
    color.setFill(); p.fill()
    let font = NSFont.systemFont(ofSize: 92, weight: .heavy)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(red: 0.08, green: 0.11, blue: 0.08, alpha: 1)]
    let s = NSAttributedString(string: label, attributes: attrs)
    let sz = s.size()
    s.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.minY + 60))
}
card(NSRect(x: 250, y: 380, width: 300, height: 380), NSColor(white: 0.85, alpha: 1), "PDF")
card(NSRect(x: 474, y: 264, width: 300, height: 380), green, "JPG")

// 转换箭头
let arrow = NSBezierPath()
arrow.lineWidth = 34; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
arrow.move(to: NSPoint(x: 600, y: 790)); arrow.curve(to: NSPoint(x: 780, y: 700), controlPoint1: NSPoint(x: 700, y: 800), controlPoint2: NSPoint(x: 770, y: 760))
arrow.move(to: NSPoint(x: 720, y: 700)); arrow.line(to: NSPoint(x: 782, y: 696)); arrow.line(to: NSPoint(x: 790, y: 760))
green.setStroke(); arrow.stroke()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))

extension NSShadow { func apply(_ f: (NSShadow) -> Void) { f(self); set() } }
