import Foundation
import Observation

/// The app's state: accounts, the clock's set-up, live prices and the clock's reports.
@MainActor
@Observable
final class AppModel {
    // MARK: Accounts (kept in the keychain)

    private(set) var aioUsername: String
    private(set) var aioKey: String
    private(set) var finnhubKey: String
    private(set) var setupDone: Bool

    var isSetUp: Bool { setupDone && !aioUsername.isEmpty && !aioKey.isEmpty }

    // MARK: The clock's set-up (kept on the phone, sent to the clock on every change)

    private var storedConfig: ClockConfig

    var config: ClockConfig {
        get { storedConfig }
        set {
            guard newValue != storedConfig else { return }
            storedConfig = newValue
            saveConfigLocally()
            scheduleSend()
        }
    }

    // MARK: Live data

    private(set) var quotes: [String: Quote] = [:]
    private(set) var quotesUpdated: Date?
    private(set) var status: ClockStatus?
    private(set) var statusDate: Date?
    private(set) var sync: SyncState = .idle
    private(set) var lastSentID: Int
    var problem: String?

    enum SyncState: Equatable {
        case idle, waiting, sending, sent
        case failed(String)
    }

    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var lastCommand: WireCommand?
    @ObservationIgnored private var started = false
    @ObservationIgnored private let defaults = UserDefaults.standard

    init() {
        aioUsername = Keychain.get(.aioUsername) ?? ""
        aioKey = Keychain.get(.aioKey) ?? ""
        finnhubKey = Keychain.get(.finnhubKey) ?? ""
        setupDone = UserDefaults.standard.bool(forKey: "setupDone")
        lastSentID = UserDefaults.standard.integer(forKey: "lastSentID")
        if let data = UserDefaults.standard.data(forKey: "config"),
           let saved = try? JSONDecoder().decode(ClockConfig.self, from: data) {
            storedConfig = saved
        } else {
            storedConfig = ClockConfig()
        }
    }

    private var aio: AdafruitIO { AdafruitIO(username: aioUsername, key: aioKey) }

    // MARK: Clock status

    /// The clock reports at least every 15 minutes while it runs.
    var clockOnline: Bool {
        guard let statusDate else { return false }
        return Date.now.timeIntervalSince(statusDate) < 20 * 60
    }

    /// True once the clock has reported the newest settings the app sent.
    var clockHasLatest: Bool {
        lastSentID != 0 && status?.set == lastSentID
    }

    var signalText: String {
        guard let rssi = status?.rssi else { return "—" }
        let word = rssi >= -60 ? "strong" : (rssi >= -72 ? "good" : "weak")
        return "\(word) signal (\(rssi) dBm)"
    }

    // MARK: Set-up

    func connectAdafruitIO(username: String, key: String) async throws {
        let client = AdafruitIO(username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                                key: key.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !client.username.isEmpty, !client.key.isEmpty else {
            throw ServiceError(message: "Enter both the username and the key.")
        }
        try await client.verify()
        try await client.ensureFeeds()
        aioUsername = client.username
        aioKey = client.key
        Keychain.set(client.username, for: .aioUsername)
        Keychain.set(client.key, for: .aioKey)
    }

    func setFinnhubKey(_ key: String) async throws {
        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            _ = try await Finnhub(token: token).quote("AAPL")
        }
        finnhubKey = token
        Keychain.set(token, for: .finnhubKey)
        if !token.isEmpty { await refreshQuotes() }
    }

    func finishSetup() {
        setupDone = true
        defaults.set(true, forKey: "setupDone")
    }

    func signOut() {
        sendTask?.cancel()
        Keychain.set(nil, for: .aioUsername)
        Keychain.set(nil, for: .aioKey)
        aioUsername = ""
        aioKey = ""
        setupDone = false
        started = false
        status = nil
        statusDate = nil
        defaults.set(false, forKey: "setupDone")
    }

    // MARK: Start-up and refreshing

    /// Called once the app is set up: makes sure the feeds exist and, on a new
    /// phone, picks up the settings the clock already has.
    func start() async {
        guard isSetUp, !started else { return }
        started = true
        do {
            try await aio.ensureFeeds()
            if !defaults.bool(forKey: "configSaved") {
                // first start on this iPhone: use what the clock already has, if anything
                if let latest = try await aio.latest(AdafruitIO.settingsFeed),
                   let wire = try? JSONDecoder().decode(WireSettings.self, from: Data(latest.value.utf8)) {
                    adopt(wire)
                    saveConfigLocally()
                } else {
                    saveConfigLocally()
                    await sendNow()
                }
            }
        } catch {
            problem = error.localizedDescription
        }
        await refreshStatus()
        await refreshQuotes()
        await fillMissingNames()
    }

    /// Keeps status and prices fresh while the app is open.
    func refreshLoop() async {
        while !Task.isCancelled {
            await refreshStatus()
            if quotesUpdated.map({ Date.now.timeIntervalSince($0) > 55 }) ?? true {
                await refreshQuotes()
            }
            try? await Task.sleep(for: .seconds(30))
        }
    }

    func refreshStatus() async {
        guard isSetUp else { return }
        do {
            if let latest = try await aio.latest(AdafruitIO.statusFeed) {
                status = try? JSONDecoder().decode(ClockStatus.self, from: Data(latest.value.utf8))
                statusDate = latest.created
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    func refreshQuotes() async {
        guard !finnhubKey.isEmpty else { return }
        let client = Finnhub(token: finnhubKey)
        for symbol in config.watchlist.map(\.symbol) {
            do {
                if let quote = try await client.quote(symbol) { quotes[symbol] = quote }
            } catch {
                problem = error.localizedDescription
                break
            }
        }
        quotesUpdated = .now
    }

    /// Company names for stocks that arrived as bare tickers.
    private func fillMissingNames() async {
        guard !finnhubKey.isEmpty else { return }
        let client = Finnhub(token: finnhubKey)
        for item in config.watchlist where item.name == item.symbol {
            guard let match = try? await client.search(item.symbol).first(where: { $0.symbol == item.symbol }),
                  let i = config.watchlist.firstIndex(where: { $0.symbol == item.symbol }) else { continue }
            config.watchlist[i].name = match.description.capitalized
        }
    }

    private func adopt(_ wire: WireSettings) {
        var c = config
        let known = Dictionary(c.watchlist.map { ($0.symbol, $0) }, uniquingKeysWith: { first, _ in first })
        c.watchlist = wire.t.map { known[$0] ?? WatchItem(symbol: $0, name: $0) }
        c.secondsPerStock = wire.r
        c.upColor = PanelColor(rawValue: wire.up) ?? .green
        c.downColor = PanelColor(rawValue: wire.dn) ?? .blue
        c.pinned = wire.pin
        c.cableMode = wire.cable ?? false
        c.alerts = (wire.a ?? []).compactMap { a in
            guard let direction = PriceAlert.Direction(rawValue: a.o) else { return nil }
            return PriceAlert(symbol: a.s, direction: direction, price: a.p)
        }
        if let n = wire.n, n.count == 2 {
            c.nightEnabled = true
            c.nightStartMinutes = Self.fromUTC(n[0])
            c.nightEndMinutes = Self.fromUTC(n[1])
        }
        lastSentID = wire.id
        config = c
    }

    // MARK: Watchlist helpers

    func add(symbol: String, name: String) {
        guard !config.watchlist.contains(where: { $0.symbol == symbol }) else { return }
        let onClock = config.clockSymbols.count < ClockConfig.maxOnClock
        config.watchlist.append(WatchItem(symbol: symbol, name: name, onClock: onClock))
        Task { await refreshQuote(symbol) }
    }

    func contains(_ symbol: String) -> Bool {
        config.watchlist.contains(where: { $0.symbol == symbol })
    }

    func name(for symbol: String) -> String {
        config.watchlist.first(where: { $0.symbol == symbol })?.name ?? symbol
    }

    private func refreshQuote(_ symbol: String) async {
        guard !finnhubKey.isEmpty else { return }
        if let quote = try? await Finnhub(token: finnhubKey).quote(symbol) { quotes[symbol] = quote }
    }

    // MARK: Sending to the clock

    private func saveConfigLocally() {
        if let data = try? JSONEncoder().encode(config) {
            defaults.set(data, forKey: "config")
            defaults.set(true, forKey: "configSaved")
        }
    }

    /// Waits a moment so a burst of changes goes out as one update.
    private func scheduleSend() {
        guard isSetUp else { return }
        sync = .waiting
        sendTask?.cancel()
        sendTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await self?.sendNow()
        }
    }

    func sendNow() async {
        guard isSetUp else { return }
        let id = max(Int(Date.now.timeIntervalSince1970), lastSentID + 1)
        do {
            let data = try JSONEncoder().encode(wireSettings(id: id))
            guard data.count <= 1000 else {
                throw ServiceError(message: "Too many stocks or alerts to send at once. Remove a few.")
            }
            sync = .sending
            try await aio.publish(String(decoding: data, as: UTF8.self), to: AdafruitIO.settingsFeed)
            lastSentID = id
            defaults.set(id, forKey: "lastSentID")
            sync = .sent
        } catch {
            sync = .failed(error.localizedDescription)
        }
    }

    /// One-off actions: "restart" or "update" (look for a new version now).
    func sendCommand(_ action: String) async {
        let now = Int(Date.now.timeIntervalSince1970)
        lastCommand = WireCommand(id: max(now, (lastCommand?.id ?? 0) + 1), action: action, at: now)
        sendTask?.cancel()
        await sendNow()
    }

    func wireSettings(id: Int) -> WireSettings {
        let symbols = config.clockSymbols
        let alerts = config.alerts
            .filter { symbols.contains($0.symbol) }
            .prefix(ClockConfig.maxAlerts)
            .map { WireAlert(s: $0.symbol, o: $0.direction.rawValue, p: ($0.price * 100).rounded() / 100) }
        var night: [Int]? = nil
        if config.nightEnabled, config.nightStartMinutes != config.nightEndMinutes {
            night = [Self.toUTC(config.nightStartMinutes), Self.toUTC(config.nightEndMinutes)]
        }
        var command = lastCommand
        if let c = command, Int(Date.now.timeIntervalSince1970) - c.at > 15 * 60 {
            command = nil  // the clock ignores commands older than 15 minutes anyway
        }
        let pin = config.pinned.flatMap { symbols.contains($0) ? $0 : nil }
        return WireSettings(id: id, t: symbols, r: config.secondsPerStock,
                            up: config.upColor.rawValue, dn: config.downColor.rawValue,
                            pin: pin, n: night, a: alerts.isEmpty ? nil : Array(alerts),
                            cable: config.cableMode ? true : nil, cmd: command)
    }

    static func toUTC(_ localMinutes: Int) -> Int {
        let offset = TimeZone.current.secondsFromGMT() / 60
        return ((localMinutes - offset) % 1440 + 1440) % 1440
    }

    static func fromUTC(_ utcMinutes: Int) -> Int {
        let offset = TimeZone.current.secondsFromGMT() / 60
        return ((utcMinutes + offset) % 1440 + 1440) % 1440
    }

    // MARK: What the clock is showing (for the LED mirror)

    func panelContent(at date: Date) -> PanelContent {
        let market = Market.state(at: date)
        let countdown = market.minutesLeft > 0
            ? String(format: "%d:%02d", market.minutesLeft / 60, market.minutesLeft % 60) : ""
        let symbols = config.clockSymbols
        guard !symbols.isEmpty else {
            return PanelContent(ticker: "ADD", change: "", price: "STOCKS", session: market.session.rawValue,
                                countdown: countdown, direction: 0, barFraction: market.fractionDone,
                                changeColor: .cyan, upColor: config.upColor.led, downColor: config.downColor.led)
        }
        let symbol: String
        if let pin = config.pinned, symbols.contains(pin) {
            symbol = pin
        } else {
            let step = max(2, config.secondsPerStock)
            symbol = symbols[(Int(date.timeIntervalSince1970) / step) % symbols.count]
        }
        return panelContent(for: symbol, market: market, countdown: countdown)
    }

    func panelContent(for symbol: String, market: MarketState = Market.state(), countdown: String = "") -> PanelContent {
        var content = PanelContent(ticker: String(symbol.prefix(10)), change: "", price: "...",
                                   session: market.session.rawValue, countdown: countdown, direction: 0,
                                   barFraction: market.fractionDone, changeColor: .cyan,
                                   upColor: config.upColor.led, downColor: config.downColor.led)
        guard let quote = quotes[symbol] else { return content }
        var pct = String(format: "%+.1f%%", quote.percent)
        if symbol.count + pct.count > 9 { pct = String(format: "%+.0f%%", quote.percent) }
        content.ticker = String(symbol.prefix(max(1, 9 - pct.count)))
        content.change = pct
        content.price = Format.price(quote.price)
        content.direction = quote.direction
        content.changeColor = quote.direction > 0 ? config.upColor.led
            : (quote.direction < 0 ? config.downColor.led : .cyan)
        return content
    }
}
