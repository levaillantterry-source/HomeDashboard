import SwiftUI

@main struct MyApp: App {
    @State private var homeKit: HomeKitStore
    @State private var homeAssistant: HomeAssistantStore
    @State private var smartHome: SmartHome
    @State private var serverStats = ServerStatsStore()
    @State private var consoles = ConsolesStore()
    @State private var portainer = PortainerStore()
    @State private var media = JellyfinStore()
    @State private var appleTV = AppleTVStore()
    @State private var speedTest = SpeedTestStore()

    init() {
        // Defaults for this house's consoles, until changed in Settings > Connexions > Consoles.
        UserDefaults.standard.register(defaults: [
            SettingsKey.ps3MAC: "fc:0f:e6:63:bb:00",
            SettingsKey.ps5Host: "192.168.10.101",
            SettingsKey.ps4Host: "192.168.10.83",
        ])
        let homeKit = HomeKitStore()
        let homeAssistant = HomeAssistantStore()
        _homeKit = State(initialValue: homeKit)
        _homeAssistant = State(initialValue: homeAssistant)
        _smartHome = State(initialValue: SmartHome(homeKit: homeKit, homeAssistant: homeAssistant))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(homeKit)
                .environment(homeAssistant)
                .environment(smartHome)
                .environment(serverStats)
                .environment(consoles)
                // Posters away from home: the session presents the client certificate to Caddy.
                .asyncImageURLSession(RemoteAccess.shared.session)
                .environment(portainer)
                .environment(media)
                .environment(appleTV)
                .environment(speedTest)
        }
    }
}
