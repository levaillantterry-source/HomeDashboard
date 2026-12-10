import SwiftUI

/// Pages reachable from Settings; the dashboard can open one directly.
enum SettingsDestination: Hashable {
    case connections, docker
}

struct SettingsView: View {
    @Environment(PortainerStore.self) private var portainer
    @Environment(JellyfinStore.self) private var jellyfin
    @Environment(AppleTVStore.self) private var appleTV
    @Environment(HomeAssistantStore.self) private var homeAssistant
    @Binding var path: [SettingsDestination]

    @AppStorage(SettingsKey.appleTVShowRemoteAfterPlay) private var showRemoteAfterPlay = true
    @AppStorage(SettingsKey.nasShareURL) private var nasShareURL = "smb://192.168.10.35"

    /// Services with an address and a key or token saved.
    private var configuredCount: Int {
        [portainer.isConfigured, jellyfin.isConfigured, homeAssistant.isConfigured, appleTV.isConfigured].filter(\.self).count
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Connexions") {
                    NavigationLink(value: SettingsDestination.connections) {
                        LabeledContent {
                            Text("\(configuredCount) sur 4")
                        } label: {
                            Label("Connexions", systemImage: "key.horizontal.fill")
                        }
                    }
                }

                Section("Processus") {
                    NavigationLink(value: SettingsDestination.docker) {
                        LabeledContent {
                            if portainer.isConfigured {
                                Text("\(portainer.runningCount) actifs sur \(portainer.allContainers.count)")
                            }
                        } label: {
                            Label("Docker", systemImage: "shippingbox.fill")
                        }
                    }
                }

                Section("Apple TV") {
                    Toggle("Ouvrir la télécommande après un lancement", isOn: $showRemoteAfterPlay)
                }

                Section {
                    TextField("Adresse du partage (ex. smb://192.168.10.35/Serveur)", text: $nasShareURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("NAS")
                } footer: {
                    Text("Ouvert dans l'app Fichiers quand tu touches la tuile NAS de l'accueil.")
                }

                Section("Maison") {
                    Text("Les accessoires et scènes proviennent de l'app Maison (HomeKit) et de Home Assistant.")
                        .foregroundStyle(.secondary)
                    NavigationLink("Diagnostic HomeKit") {
                        HomeKitDiagnosticView()
                    }
                }
            }
            .navigationTitle("Réglages")
            .navigationDestination(for: SettingsDestination.self) { destination in
                switch destination {
                case .connections: ConnectionsView()
                case .docker: DockerView()
                }
            }
        }
    }
}

#Preview {
    SettingsView(path: .constant([]))
        .environment(PortainerStore())
        .environment(JellyfinStore())
        .environment(AppleTVStore())
        .environment(HomeAssistantStore())
        .environment(HomeKitStore())
        .environment(ServerStatsStore())
}
