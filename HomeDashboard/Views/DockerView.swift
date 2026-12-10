import SwiftUI

struct DockerView: View {
    @Environment(PortainerStore.self) private var store
    @Environment(ServerStatsStore.self) private var serverStats
    @State private var searchText = ""

    /// Pushed from Settings > Processus, so it has no NavigationStack of its own.
    var body: some View {
        Group {
            if !store.isConfigured {
                ContentUnavailableView(
                    "Portainer non configuré",
                    systemImage: "shippingbox",
                    description: Text("Renseigne l'URL et la clé d'API dans Réglages > Connexions.")
                )
            } else if store.environments.isEmpty, store.isLoading {
                ProgressView("Connexion à Portainer…")
            } else {
                list
            }
        }
        .navigationTitle("Docker")
    }

    private var list: some View {
        List {
            if serverStats.isConfigured {
                Section {
                    ServerMemoryCard(stats: serverStats.stats, errorMessage: serverStats.errorMessage,
                                     containerMemory: store.totalContainerMemory)
                }
            }
            if let error = store.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            ForEach(store.environments) { environment in
                Section {
                    if let error = environment.errorMessage {
                        Text(error)
                            .foregroundStyle(.red)
                    }
                    ForEach(filtered(environment.containers)) { container in
                        ContainerRow(container: container, environment: environment)
                    }
                } header: {
                    HStack {
                        Circle()
                            .fill(environment.endpoint.isUp ? .green : .red)
                            .frame(width: 8, height: 8)
                        Text(environment.endpoint.name)
                        Spacer()
                        Text("\(environment.containers.filter(\.isRunning).count)/\(environment.containers.count)")
                    }
                }
            }
            if let lastUpdate = store.lastUpdate {
                Text("Mis à jour \(lastUpdate, style: .relative)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .searchable(text: $searchText, prompt: "Rechercher un conteneur")
        .refreshable {
            async let containers: Void = store.refresh()
            async let server: Void = serverStats.refresh()
            _ = await (containers, server)
        }
    }

    private func filtered(_ containers: [DockerContainer]) -> [DockerContainer] {
        guard !searchText.isEmpty else { return containers }
        return containers.filter {
            $0.displayName.localizedStandardContains(searchText) || $0.image.localizedStandardContains(searchText)
        }
    }
}

private struct ContainerRow: View {
    @Environment(PortainerStore.self) private var store
    @Environment(ServerStatsStore.self) private var serverStats
    let container: DockerContainer
    let environment: DockerEnvironment
    /// Restart and stop interrupt a service (Pi-hole DNS, Homebridge…), so they are confirmed first.
    @State private var pendingAction: ContainerAction?
    @State private var webURL: URL?
    @State private var isEditingAddress = false
    @State private var addressDraft = ""

    var body: some View {
        HStack {
            ContainerStatusDot(container: container)
            VStack(alignment: .leading) {
                Text(container.displayName)
                Text(container.image)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(container.status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let memory = store.memoryUsage[container.id] {
                    Label(memoryText(memory), systemImage: "memorychip")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.blue)
                }
            }
            Spacer()
            if store.busyContainerIDs.contains(container.id) {
                ProgressView()
                    .frame(width: 44, height: 44)
            } else if container.isRunning {
                HStack(spacing: 12) {
                    Button("Arrêter", systemImage: "stop.circle.fill") { pendingAction = .stop }
                        .foregroundStyle(.red)
                    Button("Redémarrer", systemImage: "arrow.clockwise.circle.fill") { pendingAction = .restart }
                        .foregroundStyle(.orange)
                }
                .labelStyle(.iconOnly)
                .font(.title2)
                .buttonStyle(.borderless)
            } else {
                Button("Démarrer", systemImage: "play.circle.fill") { perform(.start) }
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .foregroundStyle(.green)
                    .buttonStyle(.borderless)
            }
        }
        .swipeActions {
            if container.isRunning {
                Button("Arrêter", systemImage: "stop.fill", role: .destructive) { pendingAction = .stop }
                Button("Redémarrer", systemImage: "arrow.clockwise") { pendingAction = .restart }
                    .tint(.orange)
            } else {
                Button("Démarrer", systemImage: "play.fill") { perform(.start) }
                    .tint(.green)
            }
        }
        .contextMenu {
            if container.isRunning {
                Button("Redémarrer", systemImage: "arrow.clockwise") { pendingAction = .restart }
                Button("Arrêter", systemImage: "stop.fill", role: .destructive) { pendingAction = .stop }
            } else {
                Button("Démarrer", systemImage: "play.fill") { perform(.start) }
            }
        }
        .contentShape(.rect)
        .onTapGesture { openWebInterface() }
        .contextMenu {
            if store.webURL(for: container) != nil {
                Button("Ouvrir l'interface web", systemImage: "safari") { openWebInterface() }
            }
            Button("Adresse de l'interface…", systemImage: "link") { editAddress() }
        }
        .webInterface(url: $webURL)
        .sheet(isPresented: $isEditingAddress) { addressEditor }
        .confirmationDialog(
            pendingAction == .stop ? "Arrêter « \(container.displayName) » ?" : "Redémarrer « \(container.displayName) » ?",
            isPresented: Binding(get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } }),
            titleVisibility: .visible,
            presenting: pendingAction
        ) { action in
            if action == .stop {
                Button("Arrêter", role: .destructive) { perform(.stop) }
            } else {
                Button("Redémarrer") { perform(.restart) }
            }
        } message: { _ in
            Text("Le service sera indisponible pendant l'opération.")
        }
    }

    /// Opens the interface, or asks for its address when the container publishes no port
    /// (those on the host network, like Home Assistant or Mosquitto).
    private func openWebInterface() {
        if let url = store.webURL(for: container) {
            webURL = url
        } else {
            editAddress()
        }
    }

    private func editAddress() {
        addressDraft = PortainerStore.customWebURL(for: container)?.absoluteString ?? ""
        isEditingAddress = true
    }

    private var addressEditor: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://192.168.10.100:8123", text: $addressDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text(container.displayName)
                } footer: {
                    Text(container.webPort == nil
                         ? "Ce conteneur ne publie aucun port — il est sans doute sur le réseau de l'hôte. Indique son adresse pour ouvrir son interface."
                         : "Laisse vide pour revenir au port publié par le conteneur. Ces adresses ne répondent que sur le réseau local.")
                }
            }
            .navigationTitle("Interface web")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { isEditingAddress = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        PortainerStore.setCustomWebURL(addressDraft, for: container)
                        isEditingAddress = false
                        if let url = store.webURL(for: container) { webURL = url }
                    }
                }
            }
        }
    }

    private func perform(_ action: ContainerAction) {
        Task { await store.perform(action, on: container, in: environment) }
    }

    /// "487 Mo · 3 %" — share of the server's memory when known.
    private func memoryText(_ bytes: Int64) -> String {
        let size = bytes.formatted(.byteCount(style: .memory))
        guard let total = serverStats.stats?.memoryTotal, total > 0 else { return size }
        let share = Double(bytes) / Double(total)
        return "\(size) · \(share.formatted(.percent.precision(.fractionLength(0))))"
    }
}

/// Server RAM usage, from the bridge running on the server.
private struct ServerMemoryCard: View {
    let stats: ServerStats?
    let errorMessage: String?
    var containerMemory: Int64 = 0

    private var isHigh: Bool { (stats?.memoryFraction ?? 0) > 0.85 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Mémoire du serveur", systemImage: "memorychip")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
                Spacer()
                if let stats {
                    Text(stats.memoryFraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(.title3.bold())
                        .monospacedDigit()
                        .foregroundStyle(isHigh ? .orange : .primary)
                        .contentTransition(.numericText())
                }
            }
            if let stats {
                Gauge(value: stats.memoryFraction) {
                    EmptyView()
                }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(isHigh ? .orange : .blue)
                .accessibilityLabel("Mémoire utilisée")
                .accessibilityValue(stats.memoryFraction.formatted(.percent.precision(.fractionLength(0))))

                Text("\(stats.memoryUsed.formatted(.byteCount(style: .memory))) utilisés sur \(stats.memoryTotal.formatted(.byteCount(style: .memory))) · \(stats.memoryAvailable.formatted(.byteCount(style: .memory))) disponibles")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if containerMemory > 0 {
                    Text("dont \(containerMemory.formatted(.byteCount(style: .memory))) pour les conteneurs")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    if stats.swapTotal > 0 {
                        Text("Swap \(stats.swapUsed.formatted(.byteCount(style: .memory)))")
                    }
                    if let load = stats.load.first {
                        Text("Charge \(load.formatted(.number.precision(.fractionLength(2)))) / \(stats.cpuCount) cœurs")
                    }
                    Text("Allumé depuis \(Duration.seconds(stats.uptime).formatted(.units(allowed: [.days, .hours], width: .abbreviated)))")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                ProgressView()
            }
        }
        .padding(.vertical, 4)
    }
}

struct ContainerStatusDot: View {
    let container: DockerContainer

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 10, height: 10)
            .accessibilityLabel(container.state)
    }

    private var color: Color {
        if container.isUnhealthy { return .orange }
        switch container.state {
        case "running": return .green
        case "paused", "restarting": return .yellow
        default: return .red
        }
    }
}
