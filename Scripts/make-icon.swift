// Desenha o ícone do Atualizador e gera Resources/AppIcon.icns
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
        NSColor(red: 0.27, green: 0.78, blue: 0.62, alpha: 1).cgColor,   // verde-água (cima)
        NSColor(red: 0.10, green: 0.42, blue: 0.86, alpha: 1).cgColor,   // azul (baixo)
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // Anel com seta (atualização), em branco
    let center = CGPoint(x: 512, y: 512)
    let radius: CGFloat = 250
    let line: CGFloat = 62
    let startAngle: CGFloat = .pi * 0.62   // abertura no alto-esquerda
    let endAngle: CGFloat = .pi * 0.62 + .pi * 1.62
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(line)
    ctx.setLineCap(.round)
    ctx.addArc(center: center, radius: radius, startAngle: endAngle, endAngle: startAngle, clockwise: true)
    ctx.strokePath()

    // Ponta da seta no fim do anel (sentido horário)
    let tip = startAngle
    let p = CGPoint(x: center.x + radius * cos(tip), y: center.y + radius * sin(tip))
    let tangent = CGVector(dx: sin(tip), dy: -cos(tip))          // direção horária
    let normal = CGVector(dx: cos(tip), dy: sin(tip))
    let head: CGFloat = 120
    let front = CGPoint(x: p.x + tangent.dx * head * 0.75, y: p.y + tangent.dy * head * 0.75)
    let back = CGPoint(x: p.x - tangent.dx * head * 0.35, y: p.y - tangent.dy * head * 0.35)
    ctx.beginPath()
    ctx.move(to: front)
    ctx.addLine(to: CGPoint(x: back.x + normal.dx * head * 0.62, y: back.y + normal.dy * head * 0.62))
    ctx.addLine(to: CGPoint(x: back.x - normal.dx * head * 0.62, y: back.y - normal.dy * head * 0.62))
    ctx.closePath()
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.setLineJoin(.round); ctx.setLineWidth(18)
    ctx.drawPath(using: .fillStroke)

    // Seta para baixo no centro (download)
    ctx.setLineWidth(56)
    ctx.move(to: CGPoint(x: 512, y: 640)); ctx.addLine(to: CGPoint(x: 512, y: 420))
    ctx.strokePath()
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 512, y: 350))
    ctx.addLine(to: CGPoint(x: 422, y: 452))
    ctx.addLine(to: CGPoint(x: 602, y: 452))
    ctx.closePath()
    ctx.setLineWidth(22)
    ctx.drawPath(using: .fillStroke)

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
