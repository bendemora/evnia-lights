// Draws the Evnia Lights app icon (a glowing rainbow on a dark tile) as a 1024x1024 PNG.
// Usage: swift tools/make-icon.swift <output.png>

import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let side = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                          space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r, g, b, a])!
}

// Tile, following the macOS icon grid: 824 pt body inside a 1024 canvas.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0, 0, 0, 0.45))
ctx.addPath(tilePath)
ctx.setFillColor(rgb(0.07, 0.07, 0.09))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [rgb(0.16, 0.16, 0.21), rgb(0.04, 0.04, 0.06)] as CFArray,
                    locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// Rainbow, centred low on the tile, each band glowing in its own colour.
let bands = [
    rgb(0.93, 0.20, 0.24), rgb(1.00, 0.55, 0.10), rgb(1.00, 0.82, 0.10),
    rgb(0.20, 0.78, 0.35), rgb(0.15, 0.55, 1.00), rgb(0.33, 0.35, 0.95), rgb(0.62, 0.30, 0.95),
]
let centre = CGPoint(x: 512, y: 340)
let outer: CGFloat = 340, width: CGFloat = 36
ctx.setLineCap(.butt)
for pass in 0..<2 {
    for (i, c) in bands.enumerated() {
        let r = outer - CGFloat(i) * width - width / 2
        ctx.saveGState()
        if pass == 0 { ctx.setShadow(offset: .zero, blur: 60, color: c) }
        ctx.setStrokeColor(c)
        ctx.setLineWidth(pass == 0 ? width : width + 1)
        ctx.addArc(center: centre, radius: r, startAngle: 0, endAngle: .pi, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// A thin lit edge along the bottom, like light falling on a desk behind a monitor.
let glow = CGGradient(colorsSpace: cs, colors: [rgb(1, 1, 1, 0.22), rgb(1, 1, 1, 0)] as CFArray,
                      locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: 420,
                       options: [])
ctx.restoreGState()

guard let img = ctx.makeImage() else { exit(1) }
let rep = NSBitmapImageRep(cgImage: img)
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
