// Desenha o ícone do Clean+ e gera Resources/AppIcon.icns
// Uso: swift Scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func draw(size: CGFloat) -> NSBitmapImageRep {
    let px = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024
    ctx.scaleBy(x: s, y: s)

    // Fundo: quadrado arredondado (grade de ícones do macOS: 824 pt com margem de 100)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(shape); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        NSColor(red: 0.36, green: 0.85, blue: 0.95, alpha: 1).cgColor,   // ciano (cima)
        NSColor(red: 0.33, green: 0.27, blue: 0.92, alpha: 1).cgColor,   // índigo (baixo)
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // Brilho de quatro pontas (limpeza) com um "+" no alto à direita (Clean+)
    func sparkle(_ c: CGPoint, _ r: CGFloat) {
        let k: CGFloat = 0.16   // quanto as curvas puxam para o centro
        let pts = [CGPoint(x: c.x, y: c.y + r), CGPoint(x: c.x + r, y: c.y),
                   CGPoint(x: c.x, y: c.y - r), CGPoint(x: c.x - r, y: c.y)]
        ctx.beginPath()
        ctx.move(to: pts[0])
        for i in 0..<4 {
            let a = pts[i], b = pts[(i + 1) % 4]
            let ctrl = CGPoint(x: c.x + (a.x + b.x - 2 * c.x) * k, y: c.y + (a.y + b.y - 2 * c.y) * k)
            ctx.addQuadCurve(to: b, control: ctrl)
        }
        ctx.closePath()
        ctx.fillPath()
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 30, color: NSColor.black.withAlphaComponent(0.22).cgColor)
    ctx.setFillColor(NSColor.white.cgColor)
    sparkle(CGPoint(x: 470, y: 470), 290)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
    sparkle(CGPoint(x: 300, y: 735), 70)

    // "+"
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(62)
    ctx.setLineCap(.round)
    let plus = CGPoint(x: 720, y: 720)
    let arm: CGFloat = 92
    ctx.move(to: CGPoint(x: plus.x - arm, y: plus.y)); ctx.addLine(to: CGPoint(x: plus.x + arm, y: plus.y))
    ctx.move(to: CGPoint(x: plus.x, y: plus.y - arm)); ctx.addLine(to: CGPoint(x: plus.x, y: plus.y + arm))
    ctx.strokePath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let rep = draw(size: CGFloat(base * scale))
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
try! draw(size: 1024).representation(using: .png, properties: [:])!
    .write(to: root.appendingPathComponent("Resources/AppIcon-1024.png"))

let out = root.appendingPathComponent("Resources/AppIcon.icns").path
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", out]
try! task.run(); task.waitUntilExit()
print(task.terminationStatus == 0 ? "Ícone gerado: \(out)" : "iconutil falhou")
