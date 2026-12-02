import Foundation

/// Colours the clock's panel can show reliably (its red wire is unreliable).
enum PanelColor: String, Codable, CaseIterable, Identifiable {
    case green, blue, cyan

    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var led: LEDColor {
        switch self {
        case .green: return .green
        case .blue: return .blue
        case .cyan: return .cyan
        }
    }
}

/// A stock in the watchlist. Only those with `onClock` are sent to the clock.
struct WatchItem: Codable, Identifiable, Hashable {
    var symbol: String
    var name: String
    var onClock: Bool = true

    var id: String { symbol }
}

struct PriceAlert: Codable, Identifiable, Hashable {
    enum Direction: String, Codable, CaseIterable, Identifiable {
        case above = ">"
        case below = "<"

        var id: String { rawValue }
        var label: String { self == .above ? "Rises above" : "Falls below" }
        var short: String { self == .above ? "above" : "below" }
    }

    var id = UUID()
    var symbol: String
    var direction: Direction
    var price: Double
}

/// Everything the app keeps about the clock's set-up. Stored on the phone and
/// sent to the clock (as `WireSettings`) whenever it changes.
struct ClockConfig: Codable, Equatable {
    var watchlist: [WatchItem] = ClockConfig.defaultWatchlist
    var secondsPerStock: Int = 5
    var upColor: PanelColor = .green
    var downColor: PanelColor = .blue
    var pinned: String? = nil
    var nightEnabled: Bool = false
    var nightStartMinutes: Int = 22 * 60  // local time, minutes after midnight
    var nightEndMinutes: Int = 7 * 60
    var alerts: [PriceAlert] = []
    var cableMode: Bool = false

    static let maxOnClock = 12
    static let maxAlerts = 10

    static let defaultWatchlist: [WatchItem] = [
        WatchItem(symbol: "AAPL", name: "Apple"),
        WatchItem(symbol: "MSFT", name: "Microsoft"),
        WatchItem(symbol: "NVDA", name: "NVIDIA"),
        WatchItem(symbol: "SPY", name: "SPDR S&P 500 ETF"),
        WatchItem(symbol: "ANT", name: "Anthropic"),
    ]

    var clockSymbols: [String] {
        Array(watchlist.filter(\.onClock).map(\.symbol).prefix(Self.maxOnClock))
    }
}

// MARK: - What travels to and from the clock (through Adafruit IO)

/// Settings in the compact form the clock reads (must stay under 1 KB).
struct WireSettings: Codable {
    var id: Int
    var t: [String]          // tickers, in order
    var r: Int               // seconds per ticker
    var up: String           // colour for rising prices
    var dn: String           // colour for falling prices
    var pin: String?         // ticker kept on screen
    var n: [Int]?            // night: [start, end] minutes after midnight UTC
    var a: [WireAlert]?      // price alerts
    var cable: Bool?         // cable mode
    var cmd: WireCommand?    // one-off command
}

struct WireAlert: Codable {
    var s: String
    var o: String
    var p: Double
}

struct WireCommand: Codable, Equatable {
    var id: Int
    var action: String
    var at: Int

    enum CodingKeys: String, CodingKey {
        case id
        case action = "do"
        case at
    }
}

/// The clock's own report, sent every 15 minutes and after each change.
struct ClockStatus: Decodable {
    var fw: Int?
    var set: Int?
    var net: String?
    var rssi: Int?
    var t: Int?
    var up: Int?
    var err: String?
    var mode: String?
    var upd: String?
    var undid: Int?
    var n: Int?
}

struct Quote: Equatable {
    var price: Double
    var change: Double
    var percent: Double

    var direction: Int { percent > 0 ? 1 : (percent < 0 ? -1 : 0) }
}

// MARK: - Formatting shared by several screens

enum Format {
    static func price(_ value: Double) -> String {
        value >= 10000 ? String(format: "%.0f", value) : String(format: "%.2f", value)
    }

    static func percent(_ value: Double) -> String {
        String(format: "%.1f%%", abs(value))
    }

    static func arrow(_ direction: Int) -> String {
        direction > 0 ? "▲" : (direction < 0 ? "▼" : "•")
    }

    static func minutesToText(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    static func ago(_ date: Date, now: Date = .now) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "\(s) s ago" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) d ago"
    }
}
