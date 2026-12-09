import AppKit
import SwiftUI

// The same two screens as the Windows launcher (FP82.Launcher/MainWindow.axaml), at the same positions, with its
// artwork, fonts and fun facts (copied from FP82.Launcher/Assets by build-launcher.sh).

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
    static let face = Color(hex: 0xC0C0C0)
}

enum Fonts {
    static func register() {
        for name in ["ms_sans_serif", "ms_sans_serif_bold"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
        }
    }
    static let regular = Font.custom("MS-Sans-Serif", fixedSize: 11)
    static let bold = Font.custom("MS-Sans-Serif-Bold", fixedSize: 11)
}

func resourceImage(_ name: String) -> Image {
    Bundle.main.url(forResource: name, withExtension: "png").flatMap { NSImage(contentsOf: $0) }.map { Image(nsImage: $0) } ?? Image(systemName: "photo")
}

extension View {
    /// Absolute placement, like the Windows launcher's Canvas.Left/Top.
    func at(_ x: CGFloat, _ y: CGFloat) -> some View { offset(x: x, y: y) }
}

/// Lets the borderless window be dragged by its artwork; right-click shows `menu` (the Futureport '82 menu).
struct WindowDragArea: NSViewRepresentable {
    var menu: (() -> [NSMenuItem])? = nil
    final class DragView: NSView {
        var items: (() -> [NSMenuItem])?
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func menu(for event: NSEvent) -> NSMenu? {
            guard let items else { return nil }
            let m = NSMenu()
            m.autoenablesItems = false
            items().forEach(m.addItem)
            return m
        }
    }
    func makeNSView(context: Context) -> NSView { let v = DragView(); v.items = menu; return v }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? DragView)?.items = menu }
}

/// Windows 3.1/9x edges: light on top/left, dark on bottom/right.
func bevel(_ c: inout GraphicsContext, _ r: CGRect, light: Color, dark: Color) {
    c.fill(Path(CGRect(x: r.minX, y: r.minY, width: r.width - 1, height: 1)), with: .color(light))
    c.fill(Path(CGRect(x: r.minX, y: r.minY, width: 1, height: r.height - 1)), with: .color(light))
    c.fill(Path(CGRect(x: r.minX, y: r.maxY - 1, width: r.width, height: 1)), with: .color(dark))
    c.fill(Path(CGRect(x: r.maxX - 1, y: r.minY, width: 1, height: r.height)), with: .color(dark))
}

/// Raised panel (window frame) or sunken field.
struct Bevel: View {
    var sunken = false
    var fill: Color = .face
    var body: some View {
        Canvas { c, size in
            let r = CGRect(origin: .zero, size: size)
            c.fill(Path(r), with: .color(fill))
            if sunken {
                bevel(&c, r, light: Color(hex: 0x808080), dark: .white)
            } else {
                bevel(&c, r, light: Color(hex: 0xDFDFDF), dark: Color(hex: 0x0A0A0A))
                bevel(&c, r.insetBy(dx: 1, dy: 1), light: .white, dark: Color(hex: 0x808080))
            }
        }
    }
}

/// The beveled push button; the default button has a black ring and bold text.
struct RetroButtonStyle: ButtonStyle {
    var isDefault = false
    @Environment(\.isEnabled) var enabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .font(isDefault ? Fonts.bold : Fonts.regular)
            .foregroundColor(enabled ? .black : Color(hex: 0x808080))
            .offset(x: pressed ? 1 : 0, y: pressed ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Canvas { c, size in
                var r = CGRect(origin: .zero, size: size)
                c.fill(Path(r), with: .color(.face))
                if isDefault { c.stroke(Path(r.insetBy(dx: 0.5, dy: 0.5)), with: .color(.black)); r = r.insetBy(dx: 1, dy: 1) }
                bevel(&c, r, light: pressed ? Color(hex: 0x0A0A0A) : .white, dark: pressed ? .white : Color(hex: 0x0A0A0A))
                bevel(&c, r.insetBy(dx: 1, dy: 1), light: pressed ? Color(hex: 0x808080) : Color(hex: 0xDFDFDF), dark: pressed ? Color(hex: 0xDFDFDF) : Color(hex: 0x808080))
            })
            .contentShape(Rectangle())
    }
}

struct RetroButton<Label: View>: View {
    var width: CGFloat, height: CGFloat = 26
    var isDefault = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    var body: some View {
        Button(action: action, label: label).buttonStyle(RetroButtonStyle(isDefault: isDefault)).frame(width: width, height: height)
    }
}

/// Title bar minimize and close buttons.
struct WindowButtons: View {
    var body: some View {
        HStack(spacing: 1) {
            RetroButton(width: 18, height: 16, action: { NSApp.keyWindow?.miniaturize(nil) }) {
                Rectangle().frame(width: 6, height: 2).offset(y: 3)
            }
            RetroButton(width: 18, height: 16, action: { NSApp.terminate(nil) }) { Text("x") }
        }
    }
}

/// Sunken progress bar filled with navy blocks (SegmentBar).
struct SegmentBar: View {
    var value: Double
    var body: some View {
        Canvas { c, size in
            let w = size.width, h = size.height
            func box(_ color: UInt32, _ x: CGFloat, _ y: CGFloat, _ bw: CGFloat, _ bh: CGFloat) { c.fill(Path(CGRect(x: x, y: y, width: bw, height: bh)), with: .color(Color(hex: color))) }
            box(0xFFFFFF, 0, 0, w, h)
            box(0x808080, 0, 0, w - 1, 1); box(0x808080, 0, 0, 1, h - 1)
            box(0x000000, 1, 1, w - 3, 1); box(0x000000, 1, 1, 1, h - 3)
            box(0xDFDFDF, 1, h - 2, w - 2, 1); box(0xDFDFDF, w - 2, 1, 1, h - 2)
            let fill = ((w - 8) * min(max(value, 0), 100) / 100).rounded()
            var x: CGFloat = 0
            while x < fill { box(0x000080, 4 + x, 4, min(9, fill - x), h - 8); x += 11 }
        }
    }
}

/// The Timeline menu's title bar: dark grey with nine diagonal stripes (RainbowBar).
struct RainbowBar: View {
    static let colors: [UInt32] = [0xFF6A00, 0x3C009B, 0xFF0000, 0x0A9CFF, 0x0040D0, 0xFF3399, 0x64C800, 0x00A096, 0xFFD200]
    var body: some View {
        Canvas { c, size in
            let w = size.width, h = size.height, slope = 0.65, stripe = 13.0
            c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x444444)))
            let left = w / 2 - stripe * Double(Self.colors.count) / 2
            for (i, color) in Self.colors.enumerated() {
                let top = left + Double(i) * stripe + slope * h / 2, bottom = top - slope * h
                var p = Path()
                p.move(to: CGPoint(x: top, y: 0))
                p.addLine(to: CGPoint(x: top + stripe + 0.5, y: 0))
                p.addLine(to: CGPoint(x: bottom + stripe + 0.5, y: h))
                p.addLine(to: CGPoint(x: bottom, y: h))
                p.closeSubpath()
                c.fill(p, with: .color(Color(hex: color)))
            }
        }
        .clipped()
    }
}

/// The spinning compact disc on the setup screen.
struct Disc: View {
    var body: some View {
        Canvas { c, _ in
            let center = CGPoint(x: 60, y: 60)
            c.fill(Path(ellipseIn: CGRect(x: 0, y: 0, width: 120, height: 120)), with: .color(Color(hex: 0xD8D8F0)))
            c.stroke(Path(ellipseIn: CGRect(x: 0.5, y: 0.5, width: 119, height: 119)), with: .color(.black))
            func wedge(_ a: CGPoint, _ b: CGPoint, _ color: Color) {
                var p = Path()
                p.move(to: center)
                p.addLine(to: a)
                p.addArc(center: center, radius: 60, startAngle: .radians(atan2(a.y - 60, a.x - 60)), endAngle: .radians(atan2(b.y - 60, b.x - 60)), clockwise: false)
                p.closeSubpath()
                c.fill(p, with: .color(color))
            }
            wedge(CGPoint(x: 11.5, y: 24.7), CGPoint(x: 51.6, y: 0.6), Color(hex: 0xFF3399))
            wedge(CGPoint(x: 108.5, y: 95.3), CGPoint(x: 68.4, y: 119.4), Color(hex: 0x0A9CFF))
            wedge(CGPoint(x: 95.3, y: 11.5), CGPoint(x: 108.5, y: 24.7), .white)
            wedge(CGPoint(x: 24.7, y: 108.5), CGPoint(x: 11.5, y: 95.3), .white)
            c.fill(Path(ellipseIn: CGRect(x: 41, y: 41, width: 38, height: 38)), with: .color(Color(hex: 0xC0C0D8)))
            c.fill(Path(ellipseIn: CGRect(x: 48, y: 48, width: 24, height: 24)), with: .color(Color(hex: 0x3C009B)))
            c.stroke(Path(ellipseIn: CGRect(x: 48.5, y: 48.5, width: 23, height: 23)), with: .color(.black))
        }
        .frame(width: 120, height: 120)
    }
}

struct RootView: View {
    @ObservedObject var model: LauncherModel
    var body: some View {
        Group {
            if model.showSetup { SetupView(model: model) } else { SplashView(model: model) }
        }
        .font(Fonts.regular)
        .foregroundColor(.black)
        .environment(\.colorScheme, .light)
    }
}

struct SplashView: View {
    @ObservedObject var model: LauncherModel
    @State var eightClicks = 0
    @State var showReleases = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.face
            resourceImage("splash").resizable().frame(width: 640, height: 336).overlay(WindowDragArea(menu: model.menuItems))
            WindowButtons().at(598, 6)
            // Easter egg: click the "8" of "82" eight times to show the release menu.
            Color.clear.contentShape(Rectangle()).frame(width: 66, height: 96).at(95, 130)
                .onTapGesture { eightClicks += 1; if eightClicks >= 8 { showReleases = true } }

            Rectangle().fill(.white).frame(width: 640, height: 2).at(0, 336)

            Text("Futureport Information Center").font(Fonts.bold).at(20, 353)
            Text("Future World Entrance").at(20, 372)
            // The release menu (easter egg) takes the "Kiosk 7" line, where there's room for a long name.
            if (showReleases || model.chosenTag != nil) && !model.releases.isEmpty { releaseMenu.at(20, 391) }
            else { Text("Kiosk 7").at(20, 391) }

            Text(model.status).lineLimit(1).truncationMode(.tail).frame(width: 296, alignment: .leading).at(328, 348)
            HStack(spacing: 8) {
                if !model.busy && model.gameInstalled { RetroButton(width: 78, action: { model.run(repair: true) }) { Text("Repair") } }
                if model.busy { RetroButton(width: 96, action: model.cancel) { Text("Cancel") } }
                if model.canRetry { RetroButton(width: 96, action: { model.run() }) { Text("Check again") } }
                if model.canInstall && !model.locationFixed {
                    RetroButton(width: 118, action: model.chooseLocation) { Text("Change location...") }
                }
                if model.canInstall { RetroButton(width: 106, isDefault: true, action: model.install) { Text("Install") } }
                else { RetroButton(width: 106, isDefault: true, action: model.play) { Text("Play") }.disabled(!model.canPlay) }
            }
            .frame(width: 296, alignment: .trailing).at(328, 368)
            Text(model.versionText).foregroundColor(Color(hex: 0x333333)).help(model.buildText).at(328, 399)

            Rectangle().stroke(.black, lineWidth: 1).frame(width: 640, height: 420).allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            if !model.detail.isEmpty {
                Text(model.detail).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .frame(width: 304, alignment: .leading)
                    .background(Color(hex: 0xFFFFE1)).border(.black)
                    .padding(.trailing, 8).padding(.bottom, 90)
            }
        }
        .frame(width: 640, height: 420)
    }

    /// Picks which release to install: the latest by default, or any other release with Mac files.
    var releaseMenu: some View {
        Button(action: popUpReleases) {
            Text("Release: \(model.chosenName) \u{25BE}").font(Fonts.regular)
                .foregroundColor(model.busy ? Color(hex: 0x808080) : .black).fixedSize()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(model.busy)
    }

    /// A plain AppKit menu at the mouse: SwiftUI's Menu clips our pixel font and is hard to style.
    func popUpReleases() {
        let menu = NSMenu()
        func add(_ title: String, _ tag: String?) {
            let item = MenuAction.item(title) { [model] in model.choose(tag) }
            item.state = model.chosenTag == tag ? .on : .off
            menu.addItem(item)
        }
        add("Latest", nil)
        menu.addItem(.separator())
        for r in model.releases { add(r.label, r.tag) }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

/// An NSMenuItem that runs a closure.
final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
    static func item(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let target = MenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(fire), keyEquivalent: "")
        item.target = target
        item.representedObject = target   // NSMenuItem holds its target weakly
        return item
    }
}

struct SetupView: View {
    @ObservedObject var model: LauncherModel
    static let factSeconds = 6.0, discSecondsPerTurn = 1.6

    var body: some View {
        ZStack(alignment: .topLeading) {
            resourceImage("setup_bg").resizable().frame(width: 800, height: 600).overlay(WindowDragArea())
            panel.at(146, 132)
        }
        .frame(width: 800, height: 600)
    }

    var panel: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color(hex: 0x000000, alpha: 0.4)).frame(width: 510, height: 372).at(7, 7)
            Bevel().frame(width: 510, height: 372)

            ZStack(alignment: .leading) {
                LinearGradient(colors: [Color(hex: 0x000080), Color(hex: 0x1084D0)], startPoint: .leading, endPoint: .trailing)
                Text("Futureport 82 Setup").font(Fonts.bold).foregroundColor(.white).padding(.horizontal, 6)
            }
            .frame(width: 502, height: 21).overlay(WindowDragArea()).at(4, 4)
            WindowButtons().at(465, 7)

            // Left panel: Timeline stripes over a spinning compact disc.
            ZStack(alignment: .topLeading) {
                Bevel(sunken: true, fill: Color(hex: 0x3C009B))
                ZStack(alignment: .topLeading) {
                    RainbowBar().frame(width: 148, height: 30)
                    Rectangle().fill(.black).frame(width: 148, height: 2).at(0, 30)
                    TimelineView(.animation) { t in
                        Disc().rotationEffect(.degrees(t.date.timeIntervalSince(model.setupStarted) / Self.discSecondsPerTurn * 360))
                    }
                    .at(14, 85)
                }
                .frame(width: 148, height: 260, alignment: .topLeading).clipped().at(1, 1)
            }
            .frame(width: 150, height: 262).at(18, 40)

            Text(model.heading).font(Fonts.bold).at(186, 42)
            Text(model.fileText).lineSpacing(2).frame(width: 306, height: 32, alignment: .topLeading).clipped().at(186, 64)

            Text("Current file").at(186, 106)
            Text("\(Int(model.fileBar))%").frame(width: 46, alignment: .trailing).at(440, 106)
            SegmentBar(value: model.fileBar).frame(width: 306, height: 22).at(186, 123)

            Text("All files").at(186, 158)
            Text("\(Int(model.allBar))%").frame(width: 46, alignment: .trailing).at(440, 158)
            SegmentBar(value: model.allBar).frame(width: 306, height: 22).at(186, 175)

            ZStack(alignment: .topLeading) {
                Bevel(sunken: true, fill: Color(hex: 0xFFFFE1))
                VStack(alignment: .leading, spacing: 5) {
                    Text("Were You Aware?").font(Fonts.bold)
                    TimelineView(.periodic(from: model.setupStarted, by: Self.factSeconds)) { t in
                        let i = Int(t.date.timeIntervalSince(model.setupStarted) / Self.factSeconds)
                        Text(model.facts.isEmpty ? "" : model.facts[i % model.facts.count]).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 11).padding(.vertical, 10)
            }
            .frame(width: 306, height: 88).at(186, 214)

            Rectangle().fill(Color(hex: 0x808080)).frame(width: 478, height: 1).at(16, 314)
            Rectangle().fill(.white).frame(width: 478, height: 1).at(16, 315)
            Text(model.amount).at(18, 337)
            RetroButton(width: 92, action: model.cancel) { Text("Cancel") }.at(400, 330)
        }
        .frame(width: 510, height: 372, alignment: .topLeading)
    }
}
