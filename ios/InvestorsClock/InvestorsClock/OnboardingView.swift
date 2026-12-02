import SwiftUI

/// First-run set-up: Adafruit IO (the link to the clock), Finnhub (prices in the
/// app), then the two lines the clock needs.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var step = 0
    @State private var username = ""
    @State private var key = ""
    @State private var finnhub = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Step \(step + 1) of 4")
                        .font(.caption.weight(.semibold))
                        .tracking(0.8)
                        .foregroundStyle(Theme.accent)
                    switch step {
                    case 0: welcome
                    case 1: adafruit
                    case 2: prices
                    default: clockLines
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(Theme.down)
                    }
                }
                .padding(20)
            }
            .background(Theme.background)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Investor's Clock")
                .font(.largeTitle.bold())
            Text("Choose the stocks your desk clock shows, its colours and alerts. The app and the clock talk through a free Adafruit IO account, so the clock keeps its Wi-Fi off between price updates.")
                .foregroundStyle(Theme.secondary)
            LEDPanelView(content: PanelContent(ticker: "ANT", change: "-1.2%", price: "121.90", session: "OPEN",
                                               countdown: "2:14", direction: -1, barFraction: 0.6,
                                               changeColor: .blue, upColor: .green, downColor: .blue))
            primaryButton("Get started") { step = 1 }
        }
    }

    private var adafruit: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect Adafruit IO")
                .font(.title.bold())
            Text("On io.adafruit.com, open the yellow key icon (\"My Key\") to see your username and active key.")
                .foregroundStyle(Theme.secondary)
            Link(destination: URL(string: "https://io.adafruit.com")!) {
                Label("Open io.adafruit.com", systemImage: "safari")
            }
            field("Username", text: $username, secure: false)
            field("Active key", text: $key, secure: true)
            primaryButton(busy ? "Checking…" : "Connect") {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        try await model.connectAdafruitIO(username: username, key: key)
                        error = nil
                        step = 2
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
            .disabled(busy || username.isEmpty || key.isEmpty)
        }
    }

    private var prices: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Prices in the app")
                .font(.title.bold())
            Text("The clock gets its prices from Finnhub. Paste a Finnhub key here too (the same free key is fine) to see prices and search for stocks in the app.")
                .foregroundStyle(Theme.secondary)
            Link(destination: URL(string: "https://finnhub.io/dashboard")!) {
                Label("Open finnhub.io", systemImage: "safari")
            }
            field("Finnhub API key", text: $finnhub, secure: true)
            primaryButton(busy ? "Checking…" : "Save key") {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        try await model.setFinnhubKey(finnhub)
                        error = nil
                        step = 3
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
            .disabled(busy || finnhub.isEmpty)
            Button("Skip for now") { error = nil; step = 3 }
                .foregroundStyle(Theme.secondary)
        }
    }

    private var clockLines: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Tell the clock")
                .font(.title.bold())
            Text("Open settings.toml on the clock's CIRCUITPY drive and fill in these two lines, using your key in place of the placeholder:")
                .foregroundStyle(Theme.secondary)
            Text("ADAFRUIT_AIO_USERNAME = \"\(model.aioUsername)\"\nADAFRUIT_AIO_KEY = \"your active key\"")
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            Text("Then save the file. The clock restarts by itself and shows your watchlist within a minute or two.")
                .foregroundStyle(Theme.secondary)
            primaryButton("Done") { model.finishSetup() }
        }
    }

    // MARK: Pieces

    private func field(_ title: String, text: Binding<String>, secure: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            Group {
                if secure {
                    SecureField(title, text: text)
                } else {
                    TextField(title, text: text)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
        }
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.accent)
        .foregroundStyle(Color.black)
    }
}
