import SwiftUI

struct AlertsView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        List {
            Section {
                AlertPreview()
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .graphiteRow()
            } footer: {
                Text("When a price crosses your level, the clock flashes ALERT with that stock for 20 seconds, once per trading day. Phone notifications aren't part of this test version.")
            }

            Section("Active · \(model.config.alerts.count) of \(ClockConfig.maxAlerts)") {
                if model.config.alerts.isEmpty {
                    Text("No alerts yet. Tap + to add one.")
                        .foregroundStyle(Theme.secondary)
                        .graphiteRow()
                }
                ForEach(model.config.alerts) { alert in
                    AlertRow(alert: alert, quote: model.quotes[alert.symbol],
                             onClock: model.config.clockSymbols.contains(alert.symbol))
                        .graphiteRow()
                }
                .onDelete { offsets in model.config.alerts.remove(atOffsets: offsets) }
            }
        }
        .graphiteList()
        .navigationTitle("Alerts")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .disabled(model.config.alerts.count >= ClockConfig.maxAlerts || model.config.clockSymbols.isEmpty)
                    .accessibilityLabel("Add an alert")
            }
        }
        .sheet(isPresented: $adding) { AddAlertView() }
    }
}

private struct AlertPreview: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let symbol = model.config.alerts.first?.symbol ?? model.config.clockSymbols.first ?? "ANT"
        var content = model.panelContent(for: symbol)
        if let alert = model.config.alerts.first {
            content.session = "ALERT"
            content.countdown = String((alert.direction.rawValue + Format.price(alert.price)).prefix(6))
            content.barFraction = 0
        } else {
            content.session = "ALERT"
            content.countdown = ">100"
            content.barFraction = 0
        }
        return LEDPanelView(content: content)
    }
}

private struct AlertRow: View {
    let alert: PriceAlert
    let quote: Quote?
    let onClock: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: alert.direction == .above ? "arrow.up.right" : "arrow.down.right")
                .foregroundStyle(alert.direction == .above ? Theme.up : Theme.down)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(alert.symbol)  \(alert.direction.label.lowercased()) \(Format.price(alert.price))")
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(onClock ? Theme.secondary : Theme.down)
            }
        }
        .padding(.vertical, 4)
    }

    private var detail: String {
        if !onClock { return "Not on the clock, so it can't go off" }
        guard let quote else { return "Flashes on the clock" }
        return "Now \(Format.price(quote.price)) · flashes on the clock"
    }
}

struct AddAlertView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var symbol = ""
    @State private var direction: PriceAlert.Direction = .above
    @State private var priceText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Stock") {
                    Picker("Stock", selection: $symbol) {
                        ForEach(model.config.clockSymbols, id: \.self) { s in
                            Text("\(s) · \(model.name(for: s))").tag(s)
                        }
                    }
                    .graphiteRow()
                    if let quote = model.quotes[symbol] {
                        LabeledContent("Now", value: Format.price(quote.price)).graphiteRow()
                    }
                }
                Section("When the price") {
                    Picker("Direction", selection: $direction) {
                        ForEach(PriceAlert.Direction.allCases) { d in Text(d.label).tag(d) }
                    }
                    .pickerStyle(.segmented)
                    .graphiteRow()
                    TextField("Price", text: $priceText)
                        .keyboardType(.decimalPad)
                        .font(.system(.body, design: .monospaced))
                        .graphiteRow()
                }
            }
            .graphiteList()
            .navigationTitle("New alert")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        guard let price else { return }
                        model.config.alerts.append(PriceAlert(symbol: symbol, direction: direction, price: price))
                        dismiss()
                    }
                    .disabled(price == nil || symbol.isEmpty)
                }
            }
            .onAppear {
                if symbol.isEmpty { symbol = model.config.clockSymbols.first ?? "" }
            }
        }
    }

    private var price: Double? {
        let text = priceText.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let value = Double(text), value > 0 else { return nil }
        return value
    }
}
