import SwiftUI

@main
struct InvestorsClockApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.isSetUp {
                MainTabView()
            } else {
                OnboardingView()
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .task(id: model.isSetUp) {
            await model.start()
        }
    }
}

struct MainTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            NavigationStack { HomeView() }
                .tabItem { Label("Clock", systemImage: "clock") }
            NavigationStack { WatchlistView() }
                .tabItem { Label("Watchlist", systemImage: "list.bullet") }
            NavigationStack { AlertsView() }
                .tabItem { Label("Alerts", systemImage: "bell") }
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await model.refreshLoop()
        }
    }
}
