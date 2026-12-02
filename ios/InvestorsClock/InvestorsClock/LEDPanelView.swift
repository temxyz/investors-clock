import SwiftUI

/// The colours the clock's 64×32 panel can show.
enum LEDColor {
    case cyan, green, blue

    var color: Color {
        switch self {
        case .cyan: return Color(hex: 0x3FE6F0)
        case .green: return Color(hex: 0x3DF58A)
        case .blue: return Color(hex: 0x4C8DFF)
        }
    }
}

/// What the clock shows for one ticker, laid out like the clock's own screen.
struct PanelContent: Equatable {
    var ticker: String
    var change: String
    var price: String
    var session: String
    var countdown: String
    var direction: Int
    var barFraction: Double
    var changeColor: LEDColor
    var upColor: LEDColor
    var downColor: LEDColor
}

/// A pixel-for-pixel picture of the clock's LED panel.
struct LEDPanelView: View {
    let content: PanelContent

    var body: some View {
        Canvas { context, size in
            let pixels = PanelRenderer.render(content)
            let pitch = size.width / 64
            let radius = pitch * 0.36

            func dot(_ x: Int, _ y: Int, grow: CGFloat = 1) -> Path {
                let r = radius * grow
                return Path(ellipseIn: CGRect(x: CGFloat(x) * pitch + pitch / 2 - r,
                                              y: CGFloat(y) * pitch + pitch / 2 - r,
                                              width: r * 2, height: r * 2))
            }

            // unlit LEDs
            var off = Path()
            for y in 0..<32 { for x in 0..<64 where pixels[y * 64 + x] == nil { off.addPath(dot(x, y)) } }
            context.fill(off, with: .color(Color(hex: 0x161A20)))

            // lit LEDs, with a soft glow underneath
            for colour in [LEDColor.cyan, .green, .blue] {
                var lit = Path()
                for y in 0..<32 { for x in 0..<64 where pixels[y * 64 + x] == colour { lit.addPath(dot(x, y)) } }
                if lit.isEmpty { continue }
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: pitch * 0.6))
                    layer.fill(lit, with: .color(colour.color.opacity(0.55)))
                }
                context.fill(lit, with: .color(colour.color))
            }
        }
        .aspectRatio(2, contentMode: .fit)
        .padding(10)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color(hex: 0x2A3039), lineWidth: 1))
        .accessibilityElement()
        .accessibilityLabel("\(content.ticker) \(content.change) \(content.price), \(content.session) \(content.countdown)")
    }
}

/// Draws the clock's screen into 64×32 pixels, using the same positions as the
/// clock program (clock_app.py).
enum PanelRenderer {
    static func render(_ c: PanelContent) -> [LEDColor?] {
        var px = [LEDColor?](repeating: nil, count: 64 * 32)

        func set(_ x: Int, _ y: Int, _ colour: LEDColor) {
            guard (0..<64).contains(x), (0..<32).contains(y) else { return }
            px[y * 64 + x] = colour
        }

        func width(_ text: String) -> Int { text.isEmpty ? 0 : text.count * 6 - 1 }

        func draw(_ text: String, x: Int, y: Int, colour: LEDColor) {
            var cx = x
            for ch in text.uppercased() {
                if let rows = PixelFont.glyphs[ch] {
                    for (r, bits) in rows.enumerated() {
                        for col in 0..<5 where Int(bits) & (0x10 >> col) != 0 {
                            set(cx + col, y + r, colour)
                        }
                    }
                }
                cx += 6
            }
        }

        // rows: ticker and change, price and arrow, session and time left
        draw(c.ticker, x: 1, y: 0, colour: .cyan)
        draw(c.change, x: 64 - width(c.change), y: 0, colour: c.changeColor)
        draw(c.price, x: 1, y: 10, colour: c.changeColor)
        draw(c.session, x: 1, y: 20, colour: .cyan)
        draw(c.countdown, x: 64 - width(c.countdown), y: 20, colour: .cyan)

        // 7×7 arrow at (56, 11)
        if c.direction != 0 {
            let up = c.direction > 0
            for r in 0..<7 {
                let half = r / 2
                let row = up ? r : 6 - r
                for col in 0..<7 where abs(col - 3) <= half {
                    set(56 + col, 11 + row, up ? c.upColor : c.downColor)
                }
            }
        }

        // session progress bar on rows 30-31
        let filled = Int(64 * max(0, min(1, c.barFraction)))
        for x in 0..<filled {
            set(x, 30, .cyan)
            set(x, 31, .cyan)
        }
        return px
    }
}

/// A 5×7 pixel font for the characters the clock shows.
enum PixelFont {
    static let glyphs: [Character: [UInt8]] = [
        " ": [0, 0, 0, 0, 0, 0, 0],
        "0": [0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E],
        "1": [0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
        "2": [0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F],
        "3": [0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E],
        "4": [0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02],
        "5": [0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
        "6": [0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E],
        "7": [0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
        "8": [0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E],
        "9": [0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C],
        "A": [0x0E, 0x11, 0x11, 0x11, 0x1F, 0x11, 0x11],
        "B": [0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E],
        "C": [0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E],
        "D": [0x1C, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1C],
        "E": [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F],
        "F": [0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10],
        "G": [0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F],
        "H": [0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11],
        "I": [0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E],
        "J": [0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0C],
        "K": [0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11],
        "L": [0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F],
        "M": [0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11],
        "N": [0x11, 0x11, 0x19, 0x15, 0x13, 0x11, 0x11],
        "O": [0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        "P": [0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10],
        "Q": [0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D],
        "R": [0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11],
        "S": [0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E],
        "T": [0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04],
        "U": [0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
        "V": [0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04],
        "W": [0x11, 0x11, 0x11, 0x15, 0x15, 0x15, 0x0A],
        "X": [0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11],
        "Y": [0x11, 0x11, 0x11, 0x0A, 0x04, 0x04, 0x04],
        "Z": [0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F],
        ".": [0, 0, 0, 0, 0, 0x0C, 0x0C],
        "%": [0x18, 0x19, 0x02, 0x04, 0x08, 0x13, 0x03],
        "+": [0, 0x04, 0x04, 0x1F, 0x04, 0x04, 0],
        "-": [0, 0, 0, 0x1F, 0, 0, 0],
        ":": [0, 0x0C, 0x0C, 0, 0x0C, 0x0C, 0],
        ">": [0x08, 0x04, 0x02, 0x01, 0x02, 0x04, 0x08],
        "<": [0x02, 0x04, 0x08, 0x10, 0x08, 0x04, 0x02],
        "!": [0x04, 0x04, 0x04, 0x04, 0x04, 0, 0x04],
        "?": [0x0E, 0x11, 0x01, 0x02, 0x04, 0, 0x04],
        "/": [0, 0x01, 0x02, 0x04, 0x08, 0x10, 0],
    ]
}

/// The LED mirror on the Home screen: changes ticker on the same schedule as the clock.
struct LiveMirror: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            LEDPanelView(content: model.panelContent(at: timeline.date))
        }
    }
}
