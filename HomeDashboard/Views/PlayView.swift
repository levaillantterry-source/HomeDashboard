import SwiftUI

/// Consoles: state, power, and the PS3 library (webMAN MOD) to launch games.
struct PlayView: View {
    @Environment(ConsolesStore.self) private var consoles
    @Environment(HomeAssistantStore.self) private var homeAssistant
    @State private var platform = PS3Game.Platform.ps3
    @State private var searchText = ""
    @State private var gameToLaunch: PS3Game?
    @State private var isConfirmingShutdown = false
    @State private var updateToInstall: PS3UpdateStatus?
    @State private var ps5GameToLaunch: PlayStationGame?
    @State private var ps5PowerAction: PS5PowerAction?
    @State private var isSendingCommand = false
    /// Hidden games, one "<console>:<id>" per line (payloads and tools the user doesn't want to see).
    @AppStorage(SettingsKey.consolesHiddenGames) private var hiddenGamesStorage = ""
    /// Consoles folded away, one key per line: only their card shows, without the library.
    @AppStorage(SettingsKey.consolesCollapsed) private var collapsedStorage = ""
    @AppStorage(SettingsKey.consolesHidesPS3Updates) private var hidesPS3Updates = false
    /// Order of the console sections, as a comma-separated list of their keys.
    @AppStorage(SettingsKey.consolesOrder) private var orderStorage = ""

    /// The consoles that have a card, in the order they appear.
    enum ConsoleKind: String, CaseIterable, Identifiable, Sendable {
        case ps3, ps5, ps4
        var id: String { rawValue }
    }

    /// Power actions of ps5-hass, keyed by the suffix of their button entity.
    enum PS5PowerAction: String, Identifiable {
        case rest = "rest_mode", powerOff = "power_off"
        var id: String { rawValue }
    }

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 12)]

    private var platforms: [PS3Game.Platform] {
        PS3Game.Platform.allCases.filter { platform in consoles.ps3Games.contains { $0.platform == platform } }
    }

    private var games: [PS3Game] {
        consoles.ps3Games.filter { game in
            !isHidden("ps3", game.id)
                && (searchText.isEmpty ? game.platform == platform : true)
                && (searchText.isEmpty || game.title.localizedStandardContains(searchText))
        }
    }

    // MARK: - Order

    /// Saved order first, then any console not yet placed; unconfigured ones are left out.
    private var orderedConsoles: [ConsoleKind] {
        let saved = orderStorage.split(separator: ",").compactMap { ConsoleKind(rawValue: String($0)) }
        let ordered = saved + ConsoleKind.allCases.filter { !saved.contains($0) }
        return ordered.filter { console in
            switch console {
            case .ps3: true
            case .ps5: consoles.isPS5Configured
            case .ps4: consoles.isPS4Configured
            }
        }
    }

    private func move(_ difference: ReorderDifference<ConsoleKind.ID, ReorderableSingleCollectionIdentifier>) {
        let moved = difference.sources.compactMap { ConsoleKind(rawValue: $0) }
        var order = orderedConsoles.filter { !moved.contains($0) }
        switch difference.destination.position {
        case .before(let id):
            order.insert(contentsOf: moved, at: order.firstIndex { $0.id == id } ?? order.count)
        default:
            order.append(contentsOf: moved)
        }
        withAnimation { orderStorage = order.map(\.rawValue).joined(separator: ",") }
    }

    @ViewBuilder
    private func section(for console: ConsoleKind) -> some View {
        switch console {
        case .ps3:
            ps3Card
            if !isCollapsed("ps3") {
                if consoles.isPS3Online, !hidesPS3Updates {
                    updatesCard
                }
                if !consoles.ps3Games.isEmpty {
                    library
                }
            }
        case .ps5:
            ps5Card
            if !isCollapsed("ps5") { ps5Library }
        case .ps4:
            ps4Card
            if !isCollapsed("ps4") { ps4Library }
        }
    }

    // MARK: - Folding

    private func isCollapsed(_ console: String) -> Bool {
        collapsedStorage.split(separator: "\n").contains(Substring(console))
    }

    private func toggleCollapsed(_ console: String) {
        var ids = Set(collapsedStorage.split(separator: "\n").map(String.init))
        if !ids.insert(console).inserted { ids.remove(console) }
        withAnimation { collapsedStorage = ids.sorted().joined(separator: "\n") }
    }

    /// Chevron shown in a card header, pointing down when its library is folded away.
    private func foldChevron(_ console: String) -> some View {
        Image(systemName: "chevron.down")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(isCollapsed(console) ? 0 : 180))
            .accessibilityLabel(isCollapsed(console) ? "Déplier" : "Replier")
    }

    // MARK: - Hidden games

    private var hiddenIDs: Set<String> {
        Set(hiddenGamesStorage.split(separator: "\n").map(String.init))
    }

    private func isHidden(_ console: String, _ id: String) -> Bool {
        hiddenIDs.contains("\(console):\(id)")
    }

    private func setHidden(_ hidden: Bool, _ console: String, _ id: String) {
        var ids = hiddenIDs
        if hidden {
            ids.insert("\(console):\(id)")
        } else {
            ids.remove("\(console):\(id)")
        }
        withAnimation { hiddenGamesStorage = ids.sorted().joined(separator: "\n") }
    }

    /// Hidden games with a readable name, for the menu that brings them back.
    private var hiddenGames: [(id: String, name: String)] {
        let names = Dictionary(uniqueKeysWithValues:
            consoles.ps3Games.map { ("ps3:\($0.id)", $0.title) }
            + consoles.ps5Games.map { ("ps5:\($0.id)", $0.name) }
            + consoles.ps4Games.map { ("ps4:\($0.id)", $0.name) })
        return hiddenIDs.sorted().map { (id: $0, name: names[$0] ?? $0) }
    }

    private func hideButton(_ console: String, _ id: String) -> some View {
        Button("Masquer", systemImage: "eye.slash") { setHidden(true, console, id) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(orderedConsoles) { console in
                        VStack(alignment: .leading, spacing: 20) {
                            section(for: console)
                        }
                    }
                    .reorderable()
                    otherConsoles
                }
                .padding()
                .reorderContainer(for: ConsoleKind.self) { difference in
                    move(difference)
                }
            }
            .navigationTitle("Jouer")
            .searchable(text: $searchText, prompt: "Rechercher un jeu PS3, PS2, PS1, PSP")
            .refreshable {
                await consoles.refresh()
                await consoles.reloadGames()
                await consoles.reloadPS4Games()
                await consoles.reloadPS5Games()
            }
            .toolbar {
                ToolbarItem {
                    Menu("Options", systemImage: "ellipsis.circle") {
                        Toggle(isOn: Binding(get: { !hidesPS3Updates },
                                             set: { show in withAnimation { hidesPS3Updates = !show } })) {
                            Label("Mises à jour PS3", systemImage: "arrow.triangle.2.circlepath")
                        }
                        if !hiddenGames.isEmpty {
                            Divider()
                            Menu("Jeux masqués", systemImage: "eye.slash") {
                                ForEach(hiddenGames, id: \.id) { game in
                                    Button(game.name, systemImage: "eye") {
                                        let parts = game.id.split(separator: ":", maxSplits: 1)
                                        setHidden(false, String(parts[0]), String(parts[1]))
                                    }
                                }
                                Divider()
                                Button("Tout réafficher", systemImage: "eye") {
                                    withAnimation { hiddenGamesStorage = "" }
                                }
                            }
                        }
                    }
                }
            }
            .task { await consoles.refresh() }
            .confirmationDialog(
                ps5PowerAction == .rest ? "Mettre la PS5 en mode repos ?" : "Éteindre la PS5 ?",
                isPresented: Binding(get: { ps5PowerAction != nil }, set: { if !$0 { ps5PowerAction = nil } }),
                titleVisibility: .visible,
                presenting: ps5PowerAction
            ) { action in
                Button(action == .rest ? "Mode repos" : "Éteindre", role: .destructive) {
                    sendCommand { await homeAssistant.pressPS5(action.rawValue) }
                }
            } message: { action in
                Text(action == .rest
                     ? "Elle ne pourra pas être réveillée depuis l'app, et le jailbreak devra être relancé au réveil."
                     : "Elle devra être rallumée avec le bouton de la console, puis le jailbreak relancé.")
            }
            .confirmationDialog("Éteindre la PS3 ?", isPresented: $isConfirmingShutdown, titleVisibility: .visible) {
                Button("Éteindre", role: .destructive) {
                    Task { await consoles.shutdownPS3() }
                }
            } message: {
                Text(consoles.ps3MAC == nil
                     ? "Elle ne pourra pas être rallumée depuis l'app : renseigne son adresse MAC dans Réglages > Connexions > Consoles."
                     : "Elle restera en veille et pourra être rallumée depuis l'app.")
            }
            .sensoryFeedback(.success, trigger: consoles.message)
            .task(id: consoles.isPS3Online) {
                if consoles.isPS3Online, consoles.updates.isEmpty { await consoles.checkUpdates() }
            }
            .confirmationDialog(
                updateToInstall.map { "Installer \($0.homebrew.name) \($0.latest ?? "") ?" } ?? "",
                isPresented: Binding(get: { updateToInstall != nil }, set: { if !$0 { updateToInstall = nil } }),
                titleVisibility: .visible,
                presenting: updateToInstall
            ) { update in
                Button("Installer", systemImage: "arrow.down.circle") {
                    Task { await consoles.install(update) }
                }
            } message: { update in
                Text(update.homebrew.needsRestart
                     ? "Le serveur télécharge le paquet, la PS3 l'installe puis redémarre. Le jeu en cours sera quitté."
                     : "Le serveur télécharge le paquet, puis la PS3 l'installe.")
            }
        }
    }

    // MARK: - Launch confirmation

    /// True while `selection` holds this very game, so the popover opens on its own tile.
    private func isShowingLaunch<Game: Identifiable>(for id: Game.ID, in selection: Binding<Game?>) -> Binding<Bool> {
        Binding(get: { selection.wrappedValue?.id == id }, set: { if !$0 { selection.wrappedValue = nil } })
    }

    private func launchPopover(title: String, console: String, message: String,
                               launch: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Lancer sur la \(console)", systemImage: "play.fill", action: launch)
                .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: 260)
        .presentationCompactAdaptation(.popover)
    }

    // MARK: - PS3

    private var ps3Card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("PlayStation 3", systemImage: "playstation.logo")
                    .font(.headline)
                Spacer()
                if consoles.isBusy { ProgressView() }
                foldChevron("ps3")
            }
            Group {
                switch consoles.ps3State {
                case .unknown:
                    if consoles.isPS3Configured {
                        Label("Recherche…", systemImage: "antenna.radiowaves.left.and.right")
                    } else {
                        Label("Renseigne son adresse dans Réglages > Connexions > Consoles.", systemImage: "info.circle")
                    }
                case .offline:
                    Label(consoles.isWakingPS3 ? "Allumage en cours…" : "Éteinte ou injoignable", systemImage: "power")
                        .foregroundStyle(.secondary)
                case .online(let status):
                    Label(statusText(status), systemImage: "circle.fill")
                        .foregroundStyle(.green)
                }
            }
            .font(.subheadline)

            if case .offline = consoles.ps3State, consoles.ps3MAC != nil {
                Button("Allumer", systemImage: "power") {
                    Task { await consoles.wakePS3() }
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(consoles.isWakingPS3)
            }
            if consoles.isPS3Online {
                HStack {
                    Button("Quitter le jeu", systemImage: "house") {
                        Task { await consoles.exitGame() }
                    }
                    Button("Éteindre", systemImage: "power", role: .destructive) {
                        isConfirmingShutdown = true
                    }
                }
                .buttonStyle(.bordered)
                .disabled(consoles.isBusy)
            }
            if let message = consoles.message, !isCollapsed("ps3") {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            if let error = consoles.errorMessage, !isCollapsed("ps3") {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 16))
        .contentShape(.rect)
        .onTapGesture { toggleCollapsed("ps3") }
    }

    private func statusText(_ status: PS3Status) -> String {
        let temperatures = [status.cpuTemperature.map { "CPU \($0) °C" }, status.rsxTemperature.map { "RSX \($0) °C" }]
            .compactMap(\.self)
        return (["Allumée"] + temperatures).joined(separator: " · ")
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 12) {
            if searchText.isEmpty {
                Picker("Plateforme", selection: $platform) {
                    ForEach(platforms) { platform in
                        Text("\(platform.rawValue) (\(consoles.ps3Games.filter { $0.platform == platform }.count))")
                            .tag(platform)
                    }
                }
                .pickerStyle(.segmented)
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(games) { game in
                    Button { gameToLaunch = game } label: {
                        GameCover(game: game, url: consoles.coverURL(for: game))
                    }
                    .buttonStyle(.plain)
                    .disabled(consoles.isBusy || !consoles.isPS3Online)
                    .contextMenu { hideButton("ps3", game.id) }
                    .popover(isPresented: isShowingLaunch(for: game.id, in: $gameToLaunch)) {
                        launchPopover(title: game.title, console: "PS3",
                                      message: "Le jeu en cours, s'il y en a un, sera quitté.") {
                            gameToLaunch = nil
                            Task { await consoles.play(game) }
                        }
                    }
                }
            }
            if games.isEmpty {
                Text("Aucun jeu").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - PS4

    private var ps4Card: some View {
        let snapshot = homeAssistant.ps4
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("PlayStation 4", systemImage: "playstation.logo")
                    .font(.headline)
                Spacer()
                foldChevron("ps4")
            }
            playStationStatusLabel(consoles.ps4Status)
                .font(.subheadline)
            if let game = snapshot?.currentGame {
                VStack(alignment: .leading) {
                    Text("En cours").font(.caption).foregroundStyle(.secondary)
                    Text(game).font(.subheadline.bold())
                }
            }
            if let details = ps4Details(snapshot) {
                Text(details).font(.caption).foregroundStyle(.secondary)
            }
            if !isCollapsed("ps4") {
                Text(snapshot == nil
                     ? "Bibliothèque lue par le serveur FTP de GoldHEN. L'intégration PS4 GoldHEN de Home Assistant est introuvable."
                     : "Bibliothèque lue par le serveur FTP de GoldHEN. Le lancement des jeux, la mise en repos et le redémarrage restent à mettre en place.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 16))
        .contentShape(.rect)
        .onTapGesture { toggleCollapsed("ps4") }
    }

    private func ps4Details(_ snapshot: HomeAssistantStore.PS4Snapshot?) -> String? {
        guard let snapshot else { return nil }
        let parts = [
            snapshot.cpuTemperature.map { "CPU \(Int($0.rounded())) °C" },
            snapshot.totalPower.map { "\(Int($0.rounded())) W" },
            snapshot.firmware.map { "firmware \($0)" },
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - PS5

    private var ps5Card: some View {
        let snapshot = homeAssistant.ps5
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("PlayStation 5", systemImage: "playstation.logo")
                    .font(.headline)
                Spacer()
                if isSendingCommand { ProgressView() }
                foldChevron("ps5")
            }
            if let snapshot, snapshot.isOn {
                Label(ps5StatusText(snapshot), systemImage: "circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.green)
                if let title = snapshot.runningTitle {
                    HStack(spacing: 12) {
                        AsyncImage(url: homeAssistant.ps5CoverURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.15)
                        }
                        .frame(width: 56, height: 56)
                        .clipShape(.rect(cornerRadius: 8))
                        VStack(alignment: .leading) {
                            Text("En cours").font(.caption).foregroundStyle(.secondary)
                            Text(title).font(.subheadline.bold()).lineLimit(2)
                        }
                    }
                }
                HStack {
                    if snapshot.runningTitle != nil {
                        Button("Fermer le jeu", systemImage: "xmark.app") {
                            sendCommand { await homeAssistant.pressPS5("close_app") }
                        }
                    }
                    Button("Repos", systemImage: "moon") { ps5PowerAction = .rest }
                    Button("Éteindre", systemImage: "power", role: .destructive) { ps5PowerAction = .powerOff }
                }
                .buttonStyle(.bordered)
                .disabled(isSendingCommand)
            } else {
                playStationStatusLabel(consoles.ps5Status)
                    .font(.subheadline)
                if !isCollapsed("ps5") {
                    Text(snapshot == nil
                         ? "Pilotage via l'intégration ps5-hass de Home Assistant : introuvable pour le moment."
                         : "Pour la piloter : allume-la, relance le jailbreak puis les payloads ps5-hass et ShadowMount Plus.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = homeAssistant.errorMessage, !isCollapsed("ps5") {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 16))
        .contentShape(.rect)
        .onTapGesture { toggleCollapsed("ps5") }
    }

    private func ps5StatusText(_ snapshot: HomeAssistantStore.PS5Snapshot) -> String {
        let details = [
            snapshot.cpuTemperature.map { "CPU \(Int($0.rounded())) °C" },
            snapshot.socPower.map { "\(Int($0.rounded())) W" },
        ]
        return (["Allumée"] + details.compactMap(\.self)).joined(separator: " · ")
    }

    private var ps4Library: some View {
        let games = consoles.ps4Games.filter {
            !isHidden("ps4", $0.id) && (searchText.isEmpty || $0.name.localizedStandardContains(searchText))
        }
        return VStack(alignment: .leading, spacing: 12) {
            if !games.isEmpty {
                Text("Jeux PS4 (\(games.count))").font(.headline)
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(games) { game in
                    PlayStationGameCover(game: game, url: consoles.ps4IconURL(for: game), console: "ps4")
                        .contextMenu { hideButton("ps4", game.id) }
                }
            }
        }
    }

    private var ps5Library: some View {
        let games = consoles.ps5Games.filter {
            !isHidden("ps5", $0.id) && (searchText.isEmpty || $0.name.localizedStandardContains(searchText))
        }
        return VStack(alignment: .leading, spacing: 12) {
            if !games.isEmpty {
                Text("Jeux PS5 (\(games.count))").font(.headline)
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(games) { game in
                    Button { ps5GameToLaunch = game } label: {
                        PlayStationGameCover(game: game, url: consoles.ps5IconURL(for: game), console: "ps5")
                    }
                    .buttonStyle(.plain)
                    .disabled(homeAssistant.ps5?.isOn != true || isSendingCommand)
                    .contextMenu { hideButton("ps5", game.id) }
                    .popover(isPresented: isShowingLaunch(for: game.id, in: $ps5GameToLaunch)) {
                        launchPopover(title: game.name, console: "PS5",
                                      message: "Le jeu en cours, s'il y en a un, sera fermé.") {
                            ps5GameToLaunch = nil
                            sendCommand { await homeAssistant.launchPS5(titleID: game.titleID) }
                        }
                    }
                }
            }
        }
    }

    /// Runs a ps5-hass command while showing progress (the store refreshes once it's done).
    private func sendCommand(_ command: @escaping () async -> Void) {
        Task {
            isSendingCommand = true
            await command()
            isSendingCommand = false
        }
    }

    // MARK: - PS5 / PS4

    @ViewBuilder
    private func playStationStatusLabel(_ status: AppleTVBridge.PlayStationStatus?) -> some View {
        switch status?.state {
        case "on":
            Label(["Allumée", status?.name, Self.firmwareText(status?.systemVersion)].compactMap(\.self).joined(separator: " · "),
                  systemImage: "circle.fill")
                .foregroundStyle(.green)
        case "standby":
            Label("En mode repos", systemImage: "moon.fill")
                .foregroundStyle(.orange)
        case "off":
            Label("Éteinte ou injoignable", systemImage: "power")
                .foregroundStyle(.secondary)
        default:
            Label("Recherche…", systemImage: "antenna.radiowaves.left.and.right")
                .foregroundStyle(.secondary)
        }
    }

    /// Remote Play reports "13600007" for firmware 13.60, "12508001" for 12.50.
    private static func firmwareText(_ version: String?) -> String? {
        guard let version, version.count >= 4,
              let major = Int(version.prefix(2)), let minor = Int(version.dropFirst(2).prefix(2)) else { return nil }
        return "firmware \(major).\(String(format: "%02d", minor))"
    }

    // MARK: - Updates

    private var updatesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Mises à jour", systemImage: "arrow.triangle.2.circlepath")
                    .font(.headline)
                Spacer()
                if consoles.isCheckingUpdates {
                    ProgressView()
                } else {
                    Button("Vérifier", systemImage: "arrow.clockwise") {
                        Task { await consoles.checkUpdates() }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }

            // Firmware: shown, never installed from the app (a failed flash can brick the console).
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Firmware")
                    Text(consoles.firmware ?? "—")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Link("Versions Evilnat", destination: URL(string: "https://www.psx-place.com/search/?q=Evilnat&o=date")!)
                    .font(.caption)
            }
            Text("À installer manuellement devant la console (Paramètres > Mise à jour système) : une coupure pendant l'écriture peut rendre la PS3 inutilisable.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Divider()

            ForEach(consoles.updates) { update in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(update.homebrew.name)
                        Text(versionText(update))
                            .font(.caption)
                            .foregroundStyle(update.isUpdateAvailable ? .orange : .secondary)
                    }
                    Spacer()
                    if consoles.installingHomebrew == update.homebrew.name {
                        ProgressView()
                    } else if update.isUpdateAvailable {
                        Button(update.installed == nil ? "Installer" : "Mettre à jour") { updateToInstall = update }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(consoles.installingHomebrew != nil)
                    } else if update.latest != nil {
                        Label("À jour", systemImage: "checkmark.circle.fill")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.green)
                    }
                }
            }
            if consoles.updates.isEmpty, !consoles.isCheckingUpdates {
                Text("Touche ↻ pour vérifier.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 16))
    }

    private func versionText(_ update: PS3UpdateStatus) -> String {
        switch (update.installed, update.latest) {
        case let (installed?, latest?) where update.isUpdateAvailable: "\(installed) → \(latest)"
        case let (installed?, _): "\(installed)"
        case let (nil, latest?): "Non installé · \(latest) disponible"
        case (nil, nil): "Version inconnue"
        }
    }

    // MARK: - Other consoles

    private var otherConsoles: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Autres consoles")
                .font(.title3.bold())
            ForEach(Self.plannedConsoles, id: \.name) { console in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: console.symbol)
                        .frame(width: 28)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(console.name)
                        Text(console.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private static let plannedConsoles: [(name: String, symbol: String, note: String)] = [
        ("Nintendo Switch", "gamecontroller", "Réveil possible avec un ESP32 ou un robot pousse-bouton."),
        ("Wii U", "gamecontroller", "Pas de pilotage à distance connu (robot pousse-bouton uniquement)."),
    ]
}

/// A cover kept on disk: shows the stored one at once, then refreshes it if the console answers.
private struct CoverImage: View {
    let key: String
    let url: URL?
    let placeholder: String
    @State private var data: Data?

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: placeholder)
                    .font(.title)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            for await cover in CoverCache.shared.covers(key: key, url: url, session: RemoteAccess.shared.session) {
                data = cover
            }
        }
    }
}

private struct GameCover: View {
    let game: PS3Game
    let url: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.secondary.opacity(0.15)
                .aspectRatio(0.8, contentMode: .fit)
                .overlay {
                    CoverImage(key: "ps3:\(game.id)", url: url, placeholder: "opticaldisc")
                }
                .clipShape(.rect(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    Text(game.platform.rawValue)
                        .font(.caption2.bold())
                        .padding(.horizontal, 4)
                        .background(.regularMaterial, in: .capsule)
                        .padding(4)
                }
            Text(game.title)
                .font(.caption)
                // Hauteur réservée : les tuiles restent alignées quelle que soit la longueur du titre.
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Lance le jeu sur la PS3")
    }
}

private struct PlayStationGameCover: View {
    let game: PlayStationGame
    let url: URL?
    /// "ps4" or "ps5": names the cached cover and the console the hint talks about.
    let console: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.secondary.opacity(0.15)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    CoverImage(key: "\(console):\(game.id)", url: url, placeholder: "gamecontroller")
                }
                .clipShape(.rect(cornerRadius: 8))
            Text(game.name)
                .font(.caption)
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Lance le jeu sur la \(console.uppercased())")
    }
}

#Preview {
    // The preview's own defaults, not the app's: points it at the PS3 on the local network.
    let _ = UserDefaults.standard.set("http://192.168.10.63", forKey: SettingsKey.ps3URL)
    PlayView()
        .environment(ConsolesStore())
        .environment(HomeAssistantStore())
}
