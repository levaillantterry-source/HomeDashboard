import SwiftUI

/// Tabs of the app; the dashboard tiles switch between them.
enum AppTab: Hashable {
    case dashboard, home, media, play, settings
}

struct ContentView: View {
    @Environment(HomeKitStore.self) private var homeKit
    @Environment(HomeAssistantStore.self) private var homeAssistant
    @Environment(ServerStatsStore.self) private var serverStats
    @Environment(ConsolesStore.self) private var consoles
    @Environment(PortainerStore.self) private var portainer
    @Environment(JellyfinStore.self) private var media
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab = AppTab.dashboard
    @State private var settingsPath: [SettingsDestination] = []
    private let remoteAccess = RemoteAccess.shared

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Accueil", systemImage: "square.grid.2x2.fill", value: .dashboard) {
                DashboardView(selectedTab: $selectedTab) {
                    settingsPath = [.docker]
                    selectedTab = .settings
                }
            }
            Tab("Maison", systemImage: "house.fill", value: .home) {
                HomeView()
            }
            Tab("Médiathèque", systemImage: "film.stack.fill", value: .media) {
                MediaView()
            }
            Tab("Jouer", systemImage: "gamecontroller.fill", value: .play) {
                PlayView()
            }
            Tab("Réglages", systemImage: "gearshape.fill", value: .settings) {
                SettingsView(path: $settingsPath)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .onChange(of: remoteAccess.isRemote) {
            Task { await refreshServerData() }
        }
        .task {
            homeKit.start()
            // Local or remote addresses must be known before the first requests.
            await remoteAccess.updateMode()
            async let docker: Void = portainer.refresh()
            async let library: Void = media.refresh()
            async let assistant: Void = homeAssistant.refresh()
            async let server: Void = serverStats.refresh()
            _ = await (docker, library, assistant, server)
        }
        .task(id: scenePhase) {
            // While the app is in the foreground: Home Assistant every 15 s,
            // containers and server memory every 30 s.
            guard scenePhase == .active else { return }
            await remoteAccess.updateMode()
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                tick += 1
                await homeAssistant.refresh()
                if tick.isMultiple(of: 2) {
                    async let docker: Void = portainer.refresh()
                    async let server: Void = serverStats.refresh()
                    async let gaming: Void = consoles.refresh()
                    _ = await (docker, server, gaming)
                }
            }
        }
    }
}

extension ContentView {
    /// Reload everything served by the home server, e.g. after switching between local and remote.
    fileprivate func refreshServerData() async {
        async let docker: Void = portainer.refresh()
        async let library: Void = media.refresh()
        async let assistant: Void = homeAssistant.refresh()
        async let server: Void = serverStats.refresh()
        async let gaming: Void = consoles.refresh()
        _ = await (docker, library, assistant, server, gaming)
    }
}

#Preview {
    ContentView()
        .environment(HomeKitStore())
        .environment(HomeAssistantStore())
        .environment(SmartHome(homeKit: HomeKitStore(), homeAssistant: HomeAssistantStore()))
        .environment(ServerStatsStore())
        .environment(ConsolesStore())
        .environment(PortainerStore())
        .environment(JellyfinStore())
        .environment(AppleTVStore())
        .environment(SpeedTestStore())
}
