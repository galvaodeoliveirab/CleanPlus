// Desenha o ícone do Clean+ e gera:
//  - Resources/AppIcon.icon  → documento do Icon Composer (camadas; o macOS gera escuro, transparente e colorido)
//  - Resources/AppIcon.icns  → ícone fixo, usado só como reserva
//  - Resources/AppIcon-1024.png
// Uso: swift Scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let fm = FileManager.default

// MARK: - Cores e formas

func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255,
            blue: CGFloat(h & 255) / 255, alpha: a)
}
func grad(_ c: [CGColor], _ l: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: c as CFArray, locations: l)!
}
let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

// O desenho usa a grade clássica de ícones do macOS: corpo de 824 pt com margem de 100 numa tela de 1024.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)

/// Forma de ícone do macOS (superelipse, cantos contínuos)
let shape: CGPath = {
    let p = CGMutablePath()
    for i in 0...360 {
        let t = CGFloat(i) * .pi / 180, n: CGFloat = 5
        let pt = CGPoint(x: body.midX + body.width / 2 * copysign(pow(abs(cos(t)), 2 / n), cos(t)),
                         y: body.midY + body.height / 2 * copysign(pow(abs(sin(t)), 2 / n), sin(t)))
        i == 0 ? p.move(to: pt) : p.addLine(to: pt)
    }
    p.closeSubpath()
    return p
}()

let plus: CGPath = {
    let c = CGPoint(x: 512, y: 500), arm: CGFloat = 270, w: CGFloat = 210
    return CGPath(roundedRect: CGRect(x: c.x - arm, y: c.y - w / 2, width: arm * 2, height: w),
                  cornerWidth: w / 2, cornerHeight: w / 2, transform: nil)
        .union(CGPath(roundedRect: CGRect(x: c.x - w / 2, y: c.y - arm, width: w, height: arm * 2),
                      cornerWidth: w / 2, cornerHeight: w / 2, transform: nil))
}()

// MARK: - Camadas

/// Fundo azul-noturno com brilho no centro (só no .icns; no ícone em camadas é o preenchimento)
func drawBackground(_ ctx: CGContext) {
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    ctx.drawLinearGradient(grad([rgb(0x1B2B6B), rgb(0x120B3D)]), start: CGPoint(x: 300, y: 924), end: CGPoint(x: 724, y: 100), options: extend)
    let glow = rgb(0x4F7BFF, 0.55)
    ctx.drawRadialGradient(grad([glow, glow.copy(alpha: 0)!]), startCenter: CGPoint(x: 512, y: 560), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 560), endRadius: 430, options: [])
    ctx.drawLinearGradient(grad([rgb(0xFFFFFF, 0.18), rgb(0xFFFFFF, 0)]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])
    ctx.restoreGState()
}

/// "+" de vidro (Clean+)
func drawPlus(_ ctx: CGContext, shadow: Bool) {
    if shadow {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: rgb(0x000018, 0.55))
        ctx.addPath(plus); ctx.setFillColor(rgb(0x6EE7F9)); ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(plus); ctx.clip()
    ctx.drawLinearGradient(grad([rgb(0x7DF3FF), rgb(0x5B8CFF), rgb(0x8B5CF6)], [0, 0.55, 1]),
                           start: CGPoint(x: 260, y: 770), end: CGPoint(x: 770, y: 230), options: extend)
    ctx.drawLinearGradient(grad([rgb(0xFFFFFF, 0.55), rgb(0xFFFFFF, 0)]),
                           start: CGPoint(x: 512, y: 770), end: CGPoint(x: 512, y: 520), options: [])
    ctx.addPath(plus); ctx.setStrokeColor(rgb(0xFFFFFF, 0.6)); ctx.setLineWidth(8); ctx.strokePath()
    ctx.restoreGState()
}

/// Brilhos de quatro pontas (limpeza)
func drawSparkles(_ ctx: CGContext, glow: Bool) {
    func sparkle(_ c: CGPoint, _ r: CGFloat) {
        let k: CGFloat = 0.16   // quanto as curvas puxam para o centro
        let pts = [CGPoint(x: c.x, y: c.y + r), CGPoint(x: c.x + r, y: c.y),
                   CGPoint(x: c.x, y: c.y - r), CGPoint(x: c.x - r, y: c.y)]
        ctx.beginPath()
        ctx.move(to: pts[0])
        for i in 0..<4 {
            let a = pts[i], b = pts[(i + 1) % 4]
            ctx.addQuadCurve(to: b, control: CGPoint(x: c.x + (a.x + b.x - 2 * c.x) * k, y: c.y + (a.y + b.y - 2 * c.y) * k))
        }
        ctx.closePath()
        ctx.fillPath()
    }
    ctx.saveGState()
    if glow { ctx.setShadow(offset: .zero, blur: 30, color: rgb(0xFFFFFF, 0.9)) }
    ctx.setFillColor(rgb(0xFFFFFF))
    sparkle(CGPoint(x: 735, y: 735), 95)
    sparkle(CGPoint(x: 820, y: 620), 38)
    ctx.restoreGState()
}

// MARK: - Renderização

func render(size: Int, _ body: (CGContext) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    body(ctx)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}
func writePNG(_ rep: NSBitmapImageRep, _ url: URL) {
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

/// Ícone fixo completo (versão clara), com a sombra e a borda que o sistema não acrescenta a um .icns
func flatIcon(size: Int) -> NSBitmapImageRep {
    render(size: size) { ctx in
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0.35))
        ctx.addPath(shape); ctx.setFillColor(rgb(0)); ctx.fillPath()
        ctx.restoreGState()
        drawBackground(ctx)
        ctx.saveGState(); ctx.addPath(shape); ctx.clip()
        ctx.addPath(shape); ctx.setStrokeColor(rgb(0xFFFFFF, 0.22)); ctx.setLineWidth(6); ctx.strokePath()
        ctx.restoreGState()
        drawPlus(ctx, shadow: true)
        drawSparkles(ctx, glow: true)
    }
}

/// Camada do Icon Composer: tela de 1024 que corresponde só ao corpo do ícone (o sistema põe forma, margem e sombra)
func layer(_ draw: @escaping (CGContext) -> Void) -> NSBitmapImageRep {
    render(size: 1024) { ctx in
        let k = 1024 / body.width
        ctx.scaleBy(x: k, y: k)
        ctx.translateBy(x: -body.minX, y: -body.minY)
        draw(ctx)
    }
}

// MARK: - .icns de reserva

let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        writePNG(flatIcon(size: base * scale), iconset.appendingPathComponent(name))
    }
}
writePNG(flatIcon(size: 1024), root.appendingPathComponent("Resources/AppIcon-1024.png"))

let icns = root.appendingPathComponent("Resources/AppIcon.icns").path
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", icns]
try! task.run(); task.waitUntilExit()
guard task.terminationStatus == 0 else { fatalError("iconutil falhou") }

// MARK: - Documento do Icon Composer
// O fundo azul-noturno é o preenchimento do próprio ícone. No modo escuro, transparente e colorido
// o macOS troca esse fundo pelo dele (como nos apps da Apple) e mantém o "+" e os brilhos por cima.

let doc = root.appendingPathComponent("Resources/AppIcon.icon")
let assets = doc.appendingPathComponent("Assets")
try? fm.removeItem(at: doc)
try! fm.createDirectory(at: assets, withIntermediateDirectories: true)

writePNG(layer { drawPlus($0, shadow: false) }, assets.appendingPathComponent("plus.png"))
writePNG(layer { drawSparkles($0, glow: false) }, assets.appendingPathComponent("sparkles.png"))

let json = """
{
  "fill" : {
    "automatic-gradient" : "extended-srgb:0.10588,0.16863,0.41961,1.00000"
  },
  "groups" : [
    {
      "layers" : [
        { "name" : "sparkles", "image-name" : "sparkles.png", "glass" : true }
      ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.5 },
      "translucency" : { "enabled" : false, "value" : 0.5 }
    },
    {
      "layers" : [
        { "name" : "plus", "image-name" : "plus.png", "glass" : true }
      ],
      "shadow" : { "kind" : "layer-color", "opacity" : 0.6 },
      "translucency" : { "enabled" : false, "value" : 0.5 }
    }
  ],
  "supported-platforms" : {
    "squares" : [ "macOS" ]
  }
}
"""
try! json.write(to: doc.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)

print("Ícone gerado: \(doc.path) e \(icns)")
