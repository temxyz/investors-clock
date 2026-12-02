import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmRestart = false
    @State private var note: String?

    var body: some View {
        @Bindable var model = model
        List {
            Section("Desk clock") {
                row("Status", model.clockOnline ? "Online" : (model.statusDate == nil ? "No report yet" : "Offline"))
                if let date = model.statusDate { row("Last report", Format.ago(date)) }
                row("Clock program", softwareText)
                row("Wi-Fi", model.status?.net ?? "—")
                row("Signal", model.signalText)
                row("File mode", fileModeText)
                if let err = model.status?.err, !err.isEmpty { row("Last problem", err) }
            }

            Section("Clock") {
                NavigationLink { DisplayView() } label: {
                    row("Display", "\(model.config.upColor.label) up · \(model.config.downColor.label) down · \(model.config.secondsPerStock) s")
                }
                .graphiteRow()
                NavigationLink { MarketHoursView() } label: {
                    row("Updates & market hours", "Every 60 s when open")
                }
                .graphiteRow()
            }

            Section {
                Button {
                    Task {
                        await model.sendCommand("update")
                        note = "Asked the clock to look for a new version at its next update."
                    }
                } label: {
                    Label("Look for a new clock program now", systemImage: "arrow.down.circle")
                }
                .graphiteRow()
                Button(role: .destructive) { confirmRestart = true } label: {
                    Label("Restart the clock", systemImage: "arrow.clockwise")
                }
                .graphiteRow()
                Toggle(isOn: $model.config.cableMode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cable mode")
                        Text("Lets a computer change the clock's files over USB. New versions can't install themselves while it's on.")
                            .font(.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .graphiteRow()
            } header: {
                Text("Clock program")
            } footer: {
                Text(note ?? "The clock checks for a new program every 6 hours and installs it by itself. If a new version fails to start, the clock goes back to the previous one.")
            }

            Section("Accounts") {
                NavigationLink { AccountsView() } label: {
                    row("Adafruit IO", model.aioUsername)
                }
                .graphiteRow()
                NavigationLink { AccountsView() } label: {
                    row("Finnhub prices", model.finnhubKey.isEmpty ? "Not set" : "Key saved")
                }
                .graphiteRow()
            }

            Section {
                row("MAC address", "10:BD:A3:5E:E0:58")
                row("Board", "MatrixPortal S3 · 64×32 LED")
            } header: {
                Text("Device")
            } footer: {
                Text("Investor's Clock app · test build")
            }
        }
        .graphiteList()
        .navigationTitle("Settings")
        .refreshable { await model.refreshStatus() }
        .confirmationDialog("Restart the clock?", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("Restart at its next update", role: .destructive) {
                Task {
                    await model.sendCommand("restart")
                    note = "The clock will restart at its next update."
                }
            }
        } message: {
            Text("It goes dark for a few seconds and then shows prices again.")
        }
    }

    private var softwareText: String {
        guard let status = model.status else { return "—" }
        var text = status.fw.map { "v\($0)" } ?? "?"
        if let upd = status.upd, !upd.isEmpty, upd != "ok" { text += " · \(upd)" }
        if let undid = status.undid { text += " · went back from v\(undid)" }
        return text
    }

    private var fileModeText: String {
        switch model.status?.mode {
        case "wifi": return "Wi-Fi (updates itself)"
        case "cable": return "Cable (USB editing)"
        default: return "—"
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.text)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .graphiteRow()
    }
}

struct DisplayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                VStack(spacing: 10) {
                    LEDPanelView(content: sample(up: true))
                    LEDPanelView(content: sample(up: false))
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                .graphiteRow()
            }

            Section {
                Picker("Price up", selection: $model.config.upColor) {
                    ForEach(PanelColor.allCases) { c in Text(c.label).tag(c) }
                }
                .graphiteRow()
                Picker("Price down", selection: $model.config.downColor) {
                    ForEach(PanelColor.allCases) { c in Text(c.label).tag(c) }
                }
                .graphiteRow()
            } header: {
                Text("Colours")
            } footer: {
                Text("Red isn't offered: this panel's red wire is unreliable. Brightness levels aren't available either, because the steady on/off display mode keeps the panel from shimmering.")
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
                Picker("On screen", selection: $model.config.pinned) {
                    Text("Rotate through all").tag(String?.none)
                    ForEach(model.config.clockSymbols, id: \.self) { s in
                        Text("Keep \(s)").tag(String?.some(s))
                    }
                }
                .graphiteRow()
            }

            Section {
                Toggle("Turn the panel off at night", isOn: $model.config.nightEnabled)
                    .graphiteRow()
                if model.config.nightEnabled {
                    DatePicker("From", selection: minutesBinding(\.nightStartMinutes), displayedComponents: .hourAndMinute)
                        .graphiteRow()
                    DatePicker("Until", selection: minutesBinding(\.nightEndMinutes), displayedComponents: .hourAndMinute)
                        .graphiteRow()
                }
            } header: {
                Text("Night")
            } footer: {
                Text("Your local time. Pressing DOWN on the clock lights it for 30 seconds.")
            }
        }
        .graphiteList()
        .navigationTitle("Display")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sample(up: Bool) -> PanelContent {
        let symbol = up ? "NVDA" : "ANT"
        var content = model.panelContent(for: symbol)
        content.ticker = symbol
        content.change = up ? "+2.1%" : "-1.2%"
        if model.quotes[symbol] == nil { content.price = up ? "182.40" : "121.90" }
        content.direction = up ? 1 : -1
        content.changeColor = up ? model.config.upColor.led : model.config.downColor.led
        return content
    }

    /// Edits "minutes after midnight" with a time picker.
    private func minutesBinding(_ path: WritableKeyPath<ClockConfig, Int>) -> Binding<Date> {
        Binding {
            let minutes = model.config[keyPath: path]
            return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            model.config[keyPath: path] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
    }
}

struct MarketHoursView: View {
    var body: some View {
        let now = Date.now
        let today = Market.periods(on: now)
        let state = Market.state(at: now)
        List {
            Section {
                Text("During market hours the clock fetches prices every 60 seconds; nights, weekends and holidays every 10 minutes. Each update turns the clock's Wi-Fi on for a few seconds, so less often keeps the panel steadier.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .graphiteRow()
            } header: {
                Text("How often prices update")
            }

            Section("US market hours · your time") {
                if today.isEmpty {
                    Text("No trading today").foregroundStyle(Theme.secondary).graphiteRow()
                }
                ForEach(today) { period in
                    HStack {
                        Text(period.session.title)
                        if state.session == period.session {
                            Text("NOW")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Theme.accent.opacity(0.12), in: Capsule())
                        }
                        Spacer()
                        Text("\(period.start.formatted(date: .omitted, time: .shortened)) – \(period.end.formatted(date: .omitted, time: .shortened))")
                            .foregroundStyle(Theme.secondary)
                            .monospacedDigit()
                    }
                    .graphiteRow()
                }
            }

            Section {
                ForEach(Market.upcomingClosures(from: now)) { closure in
                    HStack {
                        Text(closure.date.formatted(.dateTime.month(.abbreviated).day()))
                            .monospacedDigit()
                            .frame(width: 56, alignment: .leading)
                        VStack(alignment: .leading) {
                            Text(closure.name)
                            Text(closure.early ? "Closes early (1 PM New York)" : "Closed")
                                .font(.caption)
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    .graphiteRow()
                }
            } header: {
                Text("Coming up")
            } footer: {
                Text("Prices from Finnhub. NYSE holiday calendar through 2028.")
            }
        }
        .graphiteList()
        .navigationTitle("Updates & hours")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AccountsView: View {
    @Environment(AppModel.self) private var model
    @State private var finnhub = ""
    @State private var busy = false
    @State private var message: String?
    @State private var confirmSignOut = false

    var body: some View {
        List {
            Section {
                LabeledContent("Username", value: model.aioUsername).graphiteRow()
                LabeledContent("Key", value: "Saved on this iPhone").graphiteRow()
                Button("Use a different Adafruit IO account", role: .destructive) { confirmSignOut = true }
                    .graphiteRow()
            } header: {
                Text("Adafruit IO")
            } footer: {
                Text("The clock needs the same username and key in its settings.toml file.")
            }

            Section {
                SecureField(model.finnhubKey.isEmpty ? "Paste your Finnhub API key" : "Key saved · paste a new one to replace it",
                            text: $finnhub)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .graphiteRow()
                Button {
                    Task {
                        busy = true
                        defer { busy = false }
                        do {
                            try await model.setFinnhubKey(finnhub)
                            finnhub = ""
                            message = "Finnhub key saved."
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                } label: {
                    if busy { ProgressView() } else { Text("Save key") }
                }
                .disabled(finnhub.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                .graphiteRow()
            } header: {
                Text("Finnhub (prices in the app)")
            } footer: {
                Text(message ?? "Free key from finnhub.io. The clock's key can be the same one.")
            }
        }
        .graphiteList()
        .navigationTitle("Accounts")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Disconnect this Adafruit IO account?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { model.signOut() }
        } message: {
            Text("Your watchlist stays on this iPhone. You'll be asked for a username and key again.")
        }
    }
}
