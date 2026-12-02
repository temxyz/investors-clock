import Foundation
import Security

// MARK: - Keychain (the Adafruit IO and Finnhub keys never leave the phone except to those services)

enum Keychain {
    enum Item: String {
        case aioUsername, aioKey, finnhubKey
    }

    private static let service = "InvestorsClock"

    static func get(_ item: Item) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: item.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String?, for item: Item) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: item.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

struct ServiceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - Adafruit IO: the mailbox between the app and the clock

struct AdafruitIO {
    var username: String
    var key: String

    static let settingsFeed = "clock-settings"
    static let statusFeed = "clock-status"

    private func request(_ path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        let url = URL(string: "https://io.adafruit.com/api/v2/")!
            .appendingPathComponent(username)
            .appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        request.setValue(key, forHTTPHeaderField: "X-AIO-Key")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 401, 403:
            throw ServiceError(message: "Adafruit IO didn't accept that username and key.")
        case 429:
            throw ServiceError(message: "Adafruit IO is limiting requests. Try again in a minute.")
        default:
            return (data, code)
        }
    }

    /// Checks the username and key.
    func verify() async throws {
        let (_, code) = try await send(request("feeds"))
        guard code == 200 else {
            throw ServiceError(message: code == 404
                ? "No Adafruit IO account with that username."
                : "Adafruit IO answered with error \(code).")
        }
    }

    /// Creates the two feeds the app and clock use, if they don't exist yet.
    func ensureFeeds() async throws {
        for feed in [Self.settingsFeed, Self.statusFeed] {
            let (_, code) = try await send(request("feeds/\(feed)"))
            if code == 200 { continue }
            let body = try JSONSerialization.data(withJSONObject: ["feed": ["name": feed, "key": feed]])
            let (data, created) = try await send(request("feeds", method: "POST", body: body))
            guard (200..<300).contains(created) else {
                let detail = String(data: data, encoding: .utf8) ?? ""
                throw ServiceError(message: "Couldn't create the \(feed) feed (error \(created)). \(detail)")
            }
        }
    }

    private struct DataPoint: Decodable {
        let value: String?
        let created_at: String?
    }

    /// The newest value on a feed, or nil if the feed is empty.
    func latest(_ feed: String) async throws -> (value: String, created: Date?)? {
        let (data, code) = try await send(request("feeds/\(feed)/data/last"))
        if code == 404 { return nil }
        guard code == 200 else { throw ServiceError(message: "Adafruit IO answered with error \(code).") }
        guard let point = try? JSONDecoder().decode(DataPoint.self, from: data),
              let value = point.value else { return nil }
        return (value, point.created_at.flatMap(Self.parseDate))
    }

    func publish(_ value: String, to feed: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["value": value])
        let (data, code) = try await send(request("feeds/\(feed)/data", method: "POST", body: body))
        guard (200..<300).contains(code) else {
            let detail = String(data: data, encoding: .utf8) ?? ""
            throw ServiceError(message: "Couldn't save to Adafruit IO (error \(code)). \(detail)")
        }
    }

    static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

// MARK: - Finnhub: prices and search for the app's own screens

struct Finnhub {
    var token: String

    struct Match: Decodable, Identifiable, Hashable {
        let description: String
        let displaySymbol: String
        let symbol: String
        let type: String

        var id: String { symbol }
    }

    private struct QuoteResponse: Decodable {
        let c: Double?
        let d: Double?
        let dp: Double?
    }

    private struct SearchResponse: Decodable {
        let result: [Match]?
    }

    private func get(_ path: String, _ items: [URLQueryItem]) async throws -> Data {
        var components = URLComponents(string: "https://finnhub.io/api/v1/" + path)!
        components.queryItems = items + [URLQueryItem(name: "token", value: token)]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: return data
        case 401, 403: throw ServiceError(message: "Finnhub didn't accept that API key.")
        case 429: throw ServiceError(message: "Finnhub is limiting requests. Prices will refresh shortly.")
        default: throw ServiceError(message: "Finnhub answered with error \(code).")
        }
    }

    /// Latest price, or nil for an unknown symbol.
    func quote(_ symbol: String) async throws -> Quote? {
        let data = try await get("quote", [URLQueryItem(name: "symbol", value: symbol)])
        let q = try JSONDecoder().decode(QuoteResponse.self, from: data)
        guard let price = q.c, price > 0 else { return nil }
        return Quote(price: price, change: q.d ?? 0, percent: q.dp ?? 0)
    }

    /// US stocks and funds matching a ticker or company name.
    func search(_ text: String) async throws -> [Match] {
        let data = try await get("search", [URLQueryItem(name: "q", value: text),
                                            URLQueryItem(name: "exchange", value: "US")])
        let results = try JSONDecoder().decode(SearchResponse.self, from: data).result ?? []
        return results.filter { Self.isPlainUSTicker($0.symbol) }
    }

    /// Tickers like AAPL or BRK.B, not foreign listings like AAPL.MX.
    static func isPlainUSTicker(_ symbol: String) -> Bool {
        let parts = symbol.split(separator: ".", omittingEmptySubsequences: false)
        guard let first = parts.first, (1...5).contains(first.count),
              first.allSatisfy({ $0.isASCII && $0.isUppercase }) else { return false }
        if parts.count == 1 { return true }
        return parts.count == 2 && parts[1].count == 1 && parts[1].allSatisfy({ $0.isASCII && $0.isUppercase })
    }
}
