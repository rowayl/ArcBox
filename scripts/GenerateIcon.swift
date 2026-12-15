import CoreGraphics
import Foundation
import ImageIO

// CoreGraphics 动态绘制 ArcBox 图标：蓝色归档箱 + 白色拉链文档

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/arcbox.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func drawIcon(size s: CGFloat) -> CGImage {
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: Int(s), height: Int(s), bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("无法创建图形上下文")
    }
    ctx.setAllowsAntialiasing(true)
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

    // 圆角底座 + 渐变
    let inset = s * 0.05
    let radius = s * 0.225
    let box = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.clip()
    let c1 = CGColor(red: 0.20, green: 0.62, blue: 0.98, alpha: 1.0)
    let c2 = CGColor(red: 0.06, green: 0.24, blue: 0.66, alpha: 1.0)
    if let g = CGGradient(colorsSpace: cs, colors: [c1, c2] as CFArray, locations: [0, 1]) {
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    }
    ctx.restoreGState()

    // 白色文档卡片
    let w = s * 0.46
    let h = s * 0.52
    let r = CGRect(x: (s - w) / 2, y: (s - h) / 2 + s * 0.02, width: w, height: h)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.97))
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: s * 0.045, cornerHeight: s * 0.045, transform: nil))
    ctx.fillPath()

    // 拉链：竖线 + 齿
    let zipX = r.midX
    ctx.setStrokeColor(c2)
    ctx.setLineWidth(max(s * 0.016, 1.2))
    ctx.setLineCap(.round)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: zipX, y: r.minY + s * 0.05))
    ctx.addLine(to: CGPoint(x: zipX, y: r.maxY - s * 0.12))
    ctx.strokePath()

    let teeth = 5
    for i in 0..<teeth {
        let y = r.minY + s * 0.11 + CGFloat(i) * (r.height - s * 0.23) / CGFloat(max(teeth - 1, 1))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: zipX - s * 0.045, y: y))
        ctx.addLine(to: CGPoint(x: zipX + s * 0.045, y: y))
        ctx.strokePath()
    }

    // 拉头
    let pull = s * 0.07
    ctx.setFillColor(c2)
    ctx.fillEllipse(in: CGRect(x: zipX - pull / 2, y: r.maxY - s * 0.145, width: pull, height: pull))

    // 顶部封口条
    ctx.setFillColor(CGColor(red: 0.85, green: 0.92, blue: 1.0, alpha: 1.0))
    ctx.fill(CGRect(x: r.minX + s * 0.05, y: r.minY + s * 0.03, width: r.width - s * 0.10, height: s * 0.022))

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to path: String) {
    let url = URL(fileURLWithPath: path)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png")
]
for (px, name) in sizes {
    writePNG(drawIcon(size: CGFloat(px)), to: "\(outDir)/\(name)")
}
print("图标已生成: \(outDir)")
