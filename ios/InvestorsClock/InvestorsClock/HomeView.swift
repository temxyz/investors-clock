import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                mirrorCard
                SyncCard()
                MarketCard()
                rotationCard
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(Theme.down)
                        .onTapGesture { model.problem = nil }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Theme.background)
        .refreshable {
            await model.refreshStatus()
            await model.refreshQuotes()
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Desk clock")
                .font(.largeTitle.bold())
                .foregroundStyle(Theme.text)
            HStack(spacing: 8) {
                StatusDot(color: model.clockOnline ? Theme.up : Theme.tertiary)
                Text(statusLine)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
            }
        }
        .padding(.top, 12)
    }

    private var statusLine: String {
        guard let date = model.statusDate else { return "Waiting for the clock's first report" }
        let network = model.status?.net ?? "Wi-Fi"
        let state = model.clockOnline ? "Online" : "Offline"
        return "\(state) · \(network) · reported \(Format.ago(date))"
    }

    private var mirrorCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionLabel(text: "On your clock now")
                    Spacer()
                    Text("LIVE MIRROR")
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.accent.opacity(0.12), in: Capsule())
                }
                LiveMirror()
                Text("On the clock: DOWN shows the next stock, UP updates prices right away.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    private var rotationCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SectionLabel(text: "In rotation · \(model.config.clockSymbols.count) stocks")
                    Spacer()
                    NavigationLink("Edit") { WatchlistView() }
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.bottom, 6)
                ForEach(model.config.clockSymbols, id: \.self) { symbol in
                    QuoteRow(symbol: symbol, name: model.name(for: symbol), quote: model.quotes[symbol])
                    if symbol != model.config.clockSymbols.last {
                        Divider().overlay(Theme.border)
                    }
                }
                if model.finnhubKey.isEmpty {
                    Text("Add a Finnhub key in Settings to see prices here.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                }
            }
        }
    }
}

struct QuoteRow: View {
    let symbol: String
    let name: String
    let quote: Quote?
    var dimmed = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(symbol)
                    .font(.system(.body, design: .monospaced).weight(.bold))
                    .foregroundStyle(dimmed ? Theme.secondary : Theme.text)
                Text(name)
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if let quote {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Format.price(quote.price))
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text("\(Format.arrow(quote.direction)) \(Format.percent(quote.percent))")
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundStyle(Theme.change(quote.direction))
                }
            } else {
                Text("—").foregroundStyle(Theme.tertiary)
            }
        }
        .padding(.vertical, 8)
    }
}

/// Whether the clock has picked up the latest change.
struct SyncCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(colour)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    private var icon: String {
        switch model.sync {
        case .failed: return "exclamationmark.triangle.fill"
        case .waiting, .sending: return "arrow.up.circle"
        default: return model.clockHasLatest ? "checkmark.circle.fill" : "clock.arrow.circlepath"
        }
    }

    private var colour: Color {
        switch model.sync {
        case .failed: return Theme.down
        case .waiting, .sending: return Theme.accent
        default: return model.clockHasLatest ? Theme.up : Theme.accent
        }
    }

    private var title: String {
        switch model.sync {
        case .failed: return "Couldn't send the change"
        case .waiting, .sending: return "Sending to the clock…"
        default: return model.clockHasLatest ? "The clock has your latest settings" : "Saved — waiting for the clock"
        }
    }

    private var detail: String {
        if case .failed(let message) = model.sync { return message }
        if model.clockHasLatest {
            return "Changes reach the clock at its next price update."
        }
        return "The clock picks changes up at its next update: about 1 minute while the market is open, up to 10 minutes otherwise. Press UP on the clock to update now."
    }
}

struct MarketCard: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let state = Market.state(at: timeline.date)
            Card {
                HStack(spacing: 12) {
                    StatusDot(color: state.session == .open ? Theme.up : (state.session == .closed || state.session == .holiday ? Theme.tertiary : Theme.accent))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(state.session.title)
                            .font(.headline)
                            .foregroundStyle(Theme.text)
                        Text(detail(state, now: timeline.date))
                            .font(.footnote)
                            .foregroundStyle(Theme.secondary)
                    }
                    Spacer()
                }
            }
        }
    }

    private func detail(_ state: MarketState, now: Date) -> String {
        let time = Date.FormatStyle().hour().minute()
        if let end = state.endsAt {
            let verb = state.session == .open ? "Closes" : "Ends"
            return "\(verb) \(end.formatted(time)) · \(Format.minutesToText(state.minutesLeft)) left"
        }
        if let open = Market.nextOpen(after: now) {
            let day = Date.FormatStyle().weekday(.abbreviated)
            let sameDay = Calendar.current.isDate(open, inSameDayAs: now)
            return "Opens " + (sameDay ? "" : open.formatted(day) + " ") + open.formatted(time)
        }
        return "US stock market"
    }
}
