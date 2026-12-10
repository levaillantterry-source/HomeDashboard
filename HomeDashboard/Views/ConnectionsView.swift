import SwiftUI
import UniformTypeIdentifiers

/// Every service the app signs in to: addresses, keys and tokens (stored in the Keychain).
struct ConnectionsView: View {
    @Environment(PortainerStore.self) private var portainer
    @Environment(JellyfinStore.self) private var jellyfin
    @Environment(AppleTVStore.self) private var appleTV
    @Environment(HomeAssistantStore.self) private var homeAssistant

    @AppStorage(SettingsKey.portainerURL) private var portainerURL = ""
    @AppStorage(SettingsKey.portainerAllowSelfSigned) private var allowSelfSigned = false
    @State private var apiKey = KeychainStore.string(for: SettingsKey.portainerAPIKey) ?? ""
    @State private var testResult: String?

    @AppStorage(SettingsKey.jellyfinURL) private var jellyfinURL = ""
    @AppStorage(SettingsKey.jellyfinUserID) private var jellyfinUserID = ""
    @State private var jellyfinAPIKey = KeychainStore.string(for: SettingsKey.jellyfinAPIKey) ?? ""
    @State private var jellyfinTestResult: String?

    @AppStorage(SettingsKey.homeAssistantURL) private var homeAssistantURL = ""
    @State private var homeAssistantToken = KeychainStore.string(for: SettingsKey.homeAssistantToken) ?? ""
    @State private var homeAssistantTestResult: String?

    @AppStorage(SettingsKey.appleTVBridgeURL) private var appleTVBridgeURL = ""
    @AppStorage(SettingsKey.remoteDomain) private var remoteDomain = ""
    @AppStorage(SettingsKey.ps3URL) private var ps3URL = ""
    @AppStorage(SettingsKey.ps3MAC) private var ps3MAC = "fc:0f:e6:63:bb:00"
    @AppStorage(SettingsKey.ps5Host) private var ps5Host = ""
    @AppStorage(SettingsKey.ps4Host) private var ps4Host = ""
    @Environment(ConsolesStore.self) private var consoles
    @State private var ps3TestResult: String?
    @State private var videoKey = KeychainStore.string(for: SettingsKey.remoteVideoKey) ?? ""
    @State private var isImportingCertificate = false
    @State private var pendingCertificate: Data?
    @State private var certificatePassword = ""
    @State private var remoteMessage: String?
    private let remoteAccess = RemoteAccess.shared
    @State private var appleTVToken = KeychainStore.string(for: SettingsKey.appleTVBridgeToken) ?? ""
    @State private var appleTVTestResult: String?

    /// Away from home: https://<service>.<domain> through Caddy, with the client certificate.
    private var remoteAccessSection: some View {
        @Bindable var remote = remoteAccess
        return Section {
            LabeledContent("État") {
                Label(remote.isRemote ? "À distance" : "À la maison",
                      systemImage: remote.isRemote ? "globe" : "house.fill")
                    .foregroundStyle(remote.isRemote ? .blue : .green)
            }
            TextField("Domaine (ex. pakko-maison.duckdns.org)", text: $remoteDomain)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { Task { await remote.updateMode() } }
            Picker("Mode", selection: $remote.preference) {
                Text("Automatique").tag(RemoteAccess.Preference.automatic)
                Text("Toujours à la maison").tag(RemoteAccess.Preference.alwaysLocal)
                Text("Toujours à distance").tag(RemoteAccess.Preference.alwaysRemote)
            }

            if let summary = remote.certificateSummary {
                LabeledContent("Certificat", value: summary)
                Button("Supprimer le certificat", role: .destructive) { remote.removeCertificate() }
            } else if pendingCertificate != nil {
                SecureField("Mot de passe du certificat", text: $certificatePassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Importer le certificat") {
                    guard let data = pendingCertificate else { return }
                    do {
                        try remote.importCertificate(data, password: certificatePassword)
                        pendingCertificate = nil
                        certificatePassword = ""
                        remoteMessage = "Certificat importé."
                    } catch {
                        remoteMessage = error.localizedDescription
                    }
                }
            } else {
                Button("Choisir le certificat (.p12)…", systemImage: "doc.badge.plus") { isImportingCertificate = true }
            }

            SecureField("Clé des liens vidéo (Infuse)", text: $videoKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Enregistrer et vérifier") {
                KeychainStore.set(videoKey, for: SettingsKey.remoteVideoKey)
                Task {
                    await remote.updateMode()
                    remoteMessage = remote.isRemote
                        ? "Hors de la maison : les services passent par \(remote.domain ?? "le domaine")."
                        : "À la maison : les adresses locales sont utilisées."
                }
            }
            if let remoteMessage {
                Text(remoteMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Accès distant")
        } footer: {
            Text("Hors de la maison, l'app passe par https://<service>.<domaine>, réservé aux appareils qui ont le certificat. Le certificat et la clé vidéo sont rangés dans le trousseau. Le partage NAS reste accessible uniquement par le VPN.")
        }
    }

    private var consolesSection: some View {
        Section {
            TextField("PS3 avec webMAN MOD (ex. http://192.168.10.63)", text: $ps3URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Adresse MAC de la PS3 (pour l'allumer)", text: $ps3MAC)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.callout.monospaced())
            TextField("Adresse de la PS5 (ex. 192.168.10.101)", text: $ps5Host)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Adresse de la PS4 (ex. 192.168.10.83)", text: $ps4Host)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Tester") {
                Task {
                    await consoles.refresh()
                    let ps3 = consoles.isPS3Online
                        ? "PS3 trouvée : \(consoles.ps3Games.count) jeux."
                        : "PS3 injoignable : est-elle allumée, avec webMAN MOD ?"
                    let ps5 = consoles.ps5Status.map { "PS5 « \($0.name ?? "?") » : \($0.state)." } ?? (ps5Host.isEmpty ? "" : "PS5 : pas de réponse.")
                    let ps4 = consoles.ps4Status.map { "PS4 « \($0.name ?? "?") » : \($0.state)." } ?? (ps4Host.isEmpty ? "" : "PS4 : pas de réponse.")
                    ps3TestResult = [ps3, ps5, ps4].filter { !$0.isEmpty }.joined(separator: "\n")
                }
            }
            if let ps3TestResult {
                Text(ps3TestResult).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Consoles")
        } footer: {
            Text("webMAN MOD n'a pas de mot de passe : hors de la maison, la PS3 n'est joignable qu'avec le certificat de l'accès distant. L'allumage et l'état de la PS5 passent par le relais du serveur.")
        }
    }

    var body: some View {
        Form {
            remoteAccessSection
            consolesSection
            Section {
                TextField("URL (ex. https://192.168.1.10:9443)", text: $portainerURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Clé d'API", text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("Accepter un certificat auto-signé", isOn: $allowSelfSigned)
                Button("Enregistrer et tester") {
                    KeychainStore.set(apiKey, for: SettingsKey.portainerAPIKey)
                    Task {
                        await portainer.refresh()
                        testResult = portainer.errorMessage ?? "Connecté : \(portainer.environments.count) environnement(s), \(portainer.allContainers.count) conteneur(s)."
                    }
                }
                if let testResult {
                    Text(testResult)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Portainer")
            } footer: {
                Text("Crée une clé dans Portainer : Mon compte > Jetons d'accès. Elle est stockée dans le trousseau.")
            }

            Section {
                TextField("URL (ex. http://192.168.10.100:8096)", text: $jellyfinURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Clé d'API", text: $jellyfinAPIKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if jellyfin.users.count > 1 {
                    Picker("Utilisateur", selection: $jellyfinUserID) {
                        ForEach(jellyfin.users) { Text($0.name).tag($0.id) }
                    }
                    .onChange(of: jellyfinUserID) {
                        Task { await jellyfin.refresh() }
                    }
                }
                Button("Enregistrer et tester") {
                    KeychainStore.set(jellyfinAPIKey, for: SettingsKey.jellyfinAPIKey)
                    Task {
                        await jellyfin.refresh()
                        jellyfinTestResult = jellyfin.errorMessage ?? jellyfin.counts.map {
                            "Connecté : \($0.movieCount) films, \($0.seriesCount) séries, \($0.episodeCount) épisodes."
                        }
                    }
                }
                if let jellyfinTestResult {
                    Text(jellyfinTestResult)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Jellyfin")
            } footer: {
                Text("Crée une clé dans Jellyfin : Tableau de bord > Clés API. Elle est stockée dans le trousseau. L'utilisateur choisi détermine la progression de lecture affichée.")
            }

            Section {
                TextField("URL (ex. http://192.168.10.100:8123)", text: $homeAssistantURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Jeton d'accès longue durée", text: $homeAssistantToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Enregistrer et tester") {
                    KeychainStore.set(homeAssistantToken, for: SettingsKey.homeAssistantToken)
                    Task { homeAssistantTestResult = await homeAssistant.testConnection() }
                }
                if let homeAssistantTestResult {
                    Text(homeAssistantTestResult)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Home Assistant")
            } footer: {
                Text("Crée un jeton dans Home Assistant : ton profil > Sécurité > Jetons d'accès longue durée. Seuls les appareils rangés dans une pièce (zone) de Home Assistant apparaissent dans l'onglet Maison ; toutes les scènes sont proposées.")
            }

            Section {
                TextField("URL du relais (ex. http://192.168.10.100:8765)", text: $appleTVBridgeURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Jeton", text: $appleTVToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Enregistrer et tester") {
                    KeychainStore.set(appleTVToken, for: SettingsKey.appleTVBridgeToken)
                    Task { appleTVTestResult = await appleTV.testConnection() }
                }
                if let appleTVTestResult {
                    Text(appleTVTestResult)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Relais Apple TV")
            } footer: {
                Text("Relais installé sur le serveur, qui réveille l'Apple TV et y ouvre le film dans Infuse. Une fois configuré, l'app demande où lire à chaque lancement. Il fournit aussi la mémoire du serveur affichée dans Processus > Docker.")
            }
        }
        .navigationTitle("Connexions")
        .fileImporter(isPresented: $isImportingCertificate, allowedContentTypes: [.pkcs12]) { result in
            switch result {
            case .success(let url):
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                do {
                    pendingCertificate = try Data(contentsOf: url)
                    remoteMessage = nil
                } catch {
                    remoteMessage = error.localizedDescription
                }
            case .failure(let error):
                remoteMessage = error.localizedDescription
            }
        }
    }
}
