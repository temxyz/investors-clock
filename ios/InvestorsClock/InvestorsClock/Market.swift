import Foundation

/// US market sessions, the same rules the clock uses (New York time, NYSE holidays).
enum MarketSession: String {
    case pre = "PRE"
    case open = "OPEN"
    case after = "AFTER"
    case closed = "CLOSED"
    case holiday = "HOLIDAY"

    var title: String {
        switch self {
        case .pre: return "Pre-market"
        case .open: return "Market open"
        case .after: return "After-hours"
        case .closed: return "Market closed"
        case .holiday: return "Market holiday"
        }
    }
}

struct MarketState {
    var session: MarketSession
    var minutesLeft: Int
    var fractionDone: Double
    var endsAt: Date?
}

struct MarketPeriod: Identifiable {
    var session: MarketSession
    var start: Date
    var end: Date
    var id: String { session.rawValue }
}

struct MarketClosure: Identifiable {
    var date: Date
    var name: String
    var early: Bool
    var id: Date { date }
}

enum Market {
    static let newYork = TimeZone(identifier: "America/New_York")!

    private static let regular: [(MarketSession, Int, Int)] = [(.pre, 240, 570), (.open, 570, 960), (.after, 960, 1200)]
    private static let early: [(MarketSession, Int, Int)] = [(.pre, 240, 570), (.open, 570, 780), (.after, 780, 1020)]

    // From the NYSE calendar (nyse.com), same as the clock's.
    static let holidays: [String: String] = [
        "2026-01-01": "New Year's Day", "2026-01-19": "Martin Luther King Jr. Day",
        "2026-02-16": "Washington's Birthday", "2026-04-03": "Good Friday",
        "2026-05-25": "Memorial Day", "2026-06-19": "Juneteenth",
        "2026-07-03": "Independence Day (observed)", "2026-09-07": "Labor Day",
        "2026-11-26": "Thanksgiving Day", "2026-12-25": "Christmas Day",
        "2027-01-01": "New Year's Day", "2027-01-18": "Martin Luther King Jr. Day",
        "2027-02-15": "Washington's Birthday", "2027-03-26": "Good Friday",
        "2027-05-31": "Memorial Day", "2027-06-18": "Juneteenth (observed)",
        "2027-07-05": "Independence Day (observed)", "2027-09-06": "Labor Day",
        "2027-11-25": "Thanksgiving Day", "2027-12-24": "Christmas Day (observed)",
        "2028-01-17": "Martin Luther King Jr. Day", "2028-02-21": "Washington's Birthday",
        "2028-04-14": "Good Friday", "2028-05-29": "Memorial Day", "2028-06-19": "Juneteenth",
        "2028-07-04": "Independence Day", "2028-09-04": "Labor Day",
        "2028-11-23": "Thanksgiving Day", "2028-12-25": "Christmas Day",
    ]
    static let earlyCloses: [String: String] = [
        "2026-11-27": "Day after Thanksgiving", "2026-12-24": "Christmas Eve",
        "2027-11-26": "Day after Thanksgiving", "2028-07-03": "Day before Independence Day",
        "2028-11-24": "Day after Thanksgiving",
    ]

    static var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = newYork
        return cal
    }

    static func dayKey(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Trading periods on the New York day containing `date` (empty on weekends and holidays).
    static func periods(on date: Date) -> [MarketPeriod] {
        let cal = calendar
        let weekday = cal.component(.weekday, from: date)  // 1 = Sunday, 7 = Saturday
        if weekday == 1 || weekday == 7 { return [] }
        let key = dayKey(date)
        if holidays[key] != nil { return [] }
        let plan = earlyCloses[key] != nil ? early : regular
        return plan.compactMap { session, from, to in
            guard let start = cal.date(bySettingHour: from / 60, minute: from % 60, second: 0, of: date),
                  let end = cal.date(bySettingHour: to / 60, minute: to % 60, second: 0, of: date) else { return nil }
            return MarketPeriod(session: session, start: start, end: end)
        }
    }

    static func state(at date: Date = .now) -> MarketState {
        let cal = calendar
        let weekday = cal.component(.weekday, from: date)
        if weekday == 1 || weekday == 7 {
            return MarketState(session: .closed, minutesLeft: 0, fractionDone: 0, endsAt: nil)
        }
        if holidays[dayKey(date)] != nil {
            return MarketState(session: .holiday, minutesLeft: 0, fractionDone: 0, endsAt: nil)
        }
        for period in periods(on: date) where date >= period.start && date < period.end {
            let left = Int((period.end.timeIntervalSince(date) / 60).rounded(.up))
            let done = date.timeIntervalSince(period.start) / period.end.timeIntervalSince(period.start)
            return MarketState(session: period.session, minutesLeft: left, fractionDone: done, endsAt: period.end)
        }
        return MarketState(session: .closed, minutesLeft: 0, fractionDone: 0, endsAt: nil)
    }

    /// Start of the next regular session after `date`.
    static func nextOpen(after date: Date = .now) -> Date? {
        for days in 0..<14 {
            guard let day = calendar.date(byAdding: .day, value: days, to: date) else { continue }
            if let open = periods(on: day).first(where: { $0.session == .open }), open.start > date {
                return open.start
            }
        }
        return nil
    }

    /// Upcoming full closures and early closes.
    static func upcomingClosures(from date: Date = .now, limit: Int = 4) -> [MarketClosure] {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = newYork
        formatter.dateFormat = "yyyy-MM-dd"
        let today = dayKey(date)
        var list: [MarketClosure] = []
        // noon New York time, so the date shows as the same day in any US time zone
        for (key, name) in holidays where key >= today {
            if let day = formatter.date(from: key) {
                list.append(MarketClosure(date: day.addingTimeInterval(12 * 3600), name: name, early: false))
            }
        }
        for (key, name) in earlyCloses where key >= today {
            if let day = formatter.date(from: key) {
                list.append(MarketClosure(date: day.addingTimeInterval(12 * 3600), name: name, early: true))
            }
        }
        return Array(list.sorted { $0.date < $1.date }.prefix(limit))
    }
}
