import SwiftUI

struct WatchlistView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                ForEach(model.config.watchlist) { item in
                    QuoteRow(symbol: item.symbol,
                             name: subtitle(for: item),
                             quote: model.quotes[item.symbol],
                             dimmed: !item.onClock)
                        .graphiteRow()
                        .swipeActions(edge: .leading) {
                            Button(item.onClock ? "Off clock" : "On clock") { toggle(item) }
                                .tint(item.onClock ? .gray : Theme.accent)
                        }
                        .contextMenu {
                            Button(item.onClock ? "Keep off the clock" : "Show on the clock",
                                   systemImage: item.onClock ? "eye.slash" : "eye") { toggle(item) }
                            if item.onClock {
                                Button(model.config.pinned == item.symbol ? "Stop keeping on screen" : "Keep on screen",
                                       systemImage: "pin") { togglePin(item) }
                            }
                        }
                }
                .onMove { from, to in model.config.watchlist.move(fromOffsets: from, toOffset: to) }
                .onDelete { offsets in
                    let removed = offsets.map { model.config.watchlist[$0].symbol }
                    model.config.watchlist.remove(atOffsets: offsets)
                    model.config.alerts.removeAll { removed.contains($0.symbol) }
                    if let pin = model.config.pinned, removed.contains(pin) { model.config.pinned = nil }
                }
            } header: {
                Text("Drag to change the order on the clock. Swipe right to keep a stock here without showing it.")
                    .textCase(nil)
            } footer: {
                Text("Up to \(ClockConfig.maxOnClock) stocks can be on the clock. Long-press a stock to keep it on screen.")
            }

            Section("Rotation") {
                Stepper(value: $model.config.secondsPerStock, in: 2...30) {
                    HStack {
                        Text("Time per stock")
                        Spacer()
                        Text("\(model.config.secondsPerStock) s").foregroundStyle(Theme.secondary)
                    }
                }
                .graphiteRow()
                Text(rotationText)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .graphiteRow()
            }
        }
        .graphiteList()
        .navigationTitle("Watchlist")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { EditButton() }
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add a stock")
            }
        }
        .sheet(isPresented: $adding) { AddStockView() }
    }

    private var rotationText: String {
        if let pin = model.config.pinned { return "\(pin) stays on screen. Long-press it to let the clock rotate again." }
        let total = model.config.clockSymbols.count * model.config.secondsPerStock
        return "A full rotation takes \(total) s."
    }

    private func subtitle(for item: WatchItem) -> String {
        var text = item.name
        if !item.onClock { text += " · off the clock" }
        if model.config.pinned == item.symbol { text += " · kept on screen" }
        return text
    }

    private func toggle(_ item: WatchItem) {
        guard let i = model.config.watchlist.firstIndex(of: item) else { return }
        if !item.onClock && model.config.clockSymbols.count >= ClockConfig.maxOnClock {
            model.problem = "The clock shows up to \(ClockConfig.maxOnClock) stocks. Take one off first."
            return
        }
        model.config.watchlist[i].onClock.toggle()
        if !model.config.watchlist[i].onClock, model.config.pinned == item.symbol {
            model.config.pinned = nil
        }
    }

    private func togglePin(_ item: WatchItem) {
        model.config.pinned = model.config.pinned == item.symbol ? nil : item.symbol
    }
}

struct AddStockView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Finnhub.Match] = []
    @State private var searching = false
    @State private var error: String?

    private static let popular: [(String, String)] = [
        ("SPY", "SPDR S&P 500 ETF"), ("QQQ", "Invesco QQQ Trust"),
        ("DIA", "SPDR Dow Jones Industrial Average ETF"), ("IWM", "iShares Russell 2000 ETF"),
        ("VTI", "Vanguard Total Stock Market ETF"),
    ]

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section("Popular funds") {
                        ForEach(Self.popular, id: \.0) { fund in
                            row(symbol: fund.0, name: fund.1, detail: "Fund")
                        }
                    }
                } else {
                    Section {
                        if searching && results.isEmpty {
                            HStack { ProgressView(); Text("Searching…").foregroundStyle(Theme.secondary) }
                                .graphiteRow()
                        }
                        ForEach(results) { match in
                            row(symbol: match.symbol, name: match.description.capitalized, detail: match.type)
                        }
                        if let typed = typedSymbol, !results.contains(where: { $0.symbol == typed }) {
                            row(symbol: typed, name: typed, detail: "Add as typed")
                        }
                    } header: {
                        Text("Results")
                    } footer: {
                        if let error { Text(error).foregroundStyle(Theme.down) }
                    }
                }
                Section {
                    Text("US stocks and funds. New stocks join the end of the rotation and reach the clock at its next update.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                        .listRowBackground(Color.clear)
                }
            }
            .graphiteList()
            .navigationTitle("Add a stock")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Ticker or company")
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .task(id: query) { await search() }
        }
    }

    /// What the user typed, if it looks like a ticker.
    private var typedSymbol: String? {
        let text = query.trimmingCharacters(in: .whitespaces).uppercased()
        return Finnhub.isPlainUSTicker(text) ? text : nil
    }

    private func row(symbol: String, name: String, detail: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(symbol).font(.system(.body, design: .monospaced).weight(.bold))
                Text("\(name) · \(detail)").font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer()
            if model.contains(symbol) {
                Text("Added").font(.subheadline).foregroundStyle(Theme.secondary)
            } else {
                Button("Add") { model.add(symbol: symbol, name: name) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .graphiteRow()
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { results = []; return }
        guard !model.finnhubKey.isEmpty else {
            results = []
            error = "Add a Finnhub key in Settings to search by company name. You can still add a ticker as typed."
            return
        }
        try? await Task.sleep(for: .milliseconds(350))  // wait until typing pauses
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            results = try await Finnhub(token: model.finnhubKey).search(text)
            error = results.isEmpty ? "No US stocks or funds match \"\(text)\"." : nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
