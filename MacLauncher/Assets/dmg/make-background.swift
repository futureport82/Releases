// Draws the DMG window background (background.png and background@2x.png in this folder).
// Run from MacLauncher:  swift Assets/dmg/make-background.swift
// The layout matches build-launcher.sh: a 640x400 window, the launcher icon at (160, 205), Applications at (480, 205).
import AppKit

let assets = URL(fileURLWithPath: "Assets")
for name in ["ms_sans_serif.ttf", "ms_sans_serif_bold.ttf"] {
    CTFontManagerRegisterFontsForURL(assets.appendingPathComponent(name) as CFURL, .process, nil)
}
let setup = NSImage(contentsOf: assets.appendingPathComponent("setup_bg.png"))!

func draw(scale: CGFloat) -> Data {
    let w = 640, h = 400
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w * Int(scale), pixelsHigh: h * Int(scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .none
    // Flip so y runs down, like Finder's icon positions.
    let t = NSAffineTransform(); t.translateX(by: 0, yBy: CGFloat(h)); t.scaleX(by: 1, yBy: -1); t.concat()
    func hex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    func fill(_ c: UInt32, _ x: CGFloat, _ y: CGFloat, _ bw: CGFloat, _ bh: CGFloat) { hex(c).setFill(); NSRect(x: x, y: y, width: bw, height: bh).fill() }

    // Window face, like the launcher.
    fill(0xC0C0C0, 0, 0, 640, 400)
    // Title band: the top of the setup screen's art ("Futureport 82 Setup"), scaled to the window width.
    NSGraphicsContext.saveGraphicsState()
    NSRect(x: 0, y: 0, width: 640, height: 58).clip()
    let t2 = NSAffineTransform(); t2.translateX(by: 0, yBy: 480); t2.scaleX(by: 1, yBy: -1); t2.concat()  // draw the image upright
    setup.draw(in: NSRect(x: 0, y: 0, width: 640, height: 480))
    NSGraphicsContext.restoreGraphicsState()
    fill(0xFFFFFF, 0, 58, 640, 1)
    fill(0x808080, 0, 59, 640, 1)

    // A chunky pixel arrow from the launcher to Applications.
    let ay: CGFloat = 197, ax: CGFloat = 255
    fill(0x000080, ax, ay, 90, 16)
    for i in 0..<20 {   // arrow head, in 2-point steps
        let x = ax + 90 + CGFloat(i) * 2
        let half = CGFloat(20 - i) * 1.4
        fill(0x000080, x, ay + 8 - half, 2, half * 2)
    }

    func text(_ s: String, bold: Bool, size: CGFloat, y: CGFloat) {
        let font = NSFont(name: bold ? "MS Sans Serif Bold" : "MS Sans Serif", size: size)
            ?? NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        let p = NSMutableParagraphStyle(); p.alignment = .center
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: p]
        // Text draws upside down in the flipped context, so flip it back around its line.
        NSGraphicsContext.saveGraphicsState()
        let f = NSAffineTransform(); f.translateX(by: 0, yBy: y * 2 + size * 1.4); f.scaleX(by: 1, yBy: -1); f.concat()
        (s as NSString).draw(in: NSRect(x: 0, y: y, width: 640, height: size * 1.4), withAttributes: a)
        NSGraphicsContext.restoreGraphicsState()
    }
    text("To install, drag the launcher onto Applications.", bold: true, size: 16, y: 312)
    text("Then open it from your Applications folder.", bold: false, size: 16, y: 338)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = assets.appendingPathComponent("dmg")
try! draw(scale: 1).write(to: out.appendingPathComponent("background.png"))
try! draw(scale: 2).write(to: out.appendingPathComponent("background@2x.png"))
print("Wrote \(out.path)/background.png and background@2x.png")
