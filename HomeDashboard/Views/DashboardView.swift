import SwiftUI

/// Overview of every service on one screen.
struct DashboardView: View {
    @Environment(HomeKitStore.self) private var homeKit
    @Environment(SmartHome.self) private var home
    @Environment(PortainerStore.self) private var portainer
    @Environment(JellyfinStore.self) private var media
    @Environment(\.openURL) private var openURL
    @AppStorage(SettingsKey.nasShareURL) private var nasShareURL = "smb://192.168.10.35"
    @Binding var selectedTab: AppTab
    /// Docker lives in Settings > Processus: the tile opens it there.
    var openDocker: () -> Void = {}

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Two columns; the speed test tile spans both.
                    Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                        GridRow {
                            tile(goTo: .home) { SummaryCard(
                                title: "Maison",
                                symbol: "house.fill",
                                tint: .orange,
                                value: home.averageTemperature.map(Self.formatTemperature) ?? "—",
                                caption: temperatureCaption,
                                warning: home.unreachableCount > 0 ? "\(home.unreachableCount) injoignable(s)" : nil
                            ) }
                            tile(action: openDocker) { SummaryCard(
                                title: "Docker",
                                symbol: "shippingbox.fill",
                                tint: .blue,
                                value: portainer.isConfigured ? "\(portainer.runningCount)" : "—",
                                caption: portainer.isConfigured ? "actifs sur \(portainer.allContainers.count)" : "Non configuré",
                                warning: portainer.problemContainers.isEmpty ? nil : "\(portainer.problemContainers.count) à vérifier"
                            ) }
                        }
                        GridRow {
                            tile(goTo: .media) { MediaCountsCard(counts: media.counts) }
                            if let storage = media.storage {
                                // Opens the NAS share in the Files app.
                                Button {
                                    if let url = URL(string: nasShareURL.trimmingCharacters(in: .whitespaces)) { openURL(url) }
                                } label: {
                                    StorageCard(storage: storage)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Color.clear
                                    .gridCellUnsizedAxes([.horizontal, .vertical])
                            }
                        }
                        GridRow {
                            SpeedTestCard()
                                .gridCellColumns(2)
                        }
                    }

                    if !media.resume.isEmpty {
                        PosterRow(title: "Reprendre", items: media.resume)
                    }
                }
                .padding()
            }
            .navigationDestination(for: JellyfinItem.self) { MediaDetailView(item: $0) }
            .navigationTitle(homeKit.homeName.isEmpty ? "Ma maison" : homeKit.homeName)
            .toolbar {
                if RemoteAccess.shared.isRemote {
                    ToolbarItem {
                        Label("Accès distant", systemImage: "globe")
                            .foregroundStyle(.blue)
                            .help("Hors de la maison : connexion par l'accès distant sécurisé")
                    }
                }
            }
            .refreshable {
                async let houseRefresh: Void = home.refresh()
                async let docker: Void = portainer.refresh()
                async let library: Void = media.refresh()
                _ = await (houseRefresh, docker, library)
            }
        }
    }

    private var temperatureCaption: String {
        let sensors = home.temperatureSensors
        switch sensors.count {
        case 0: return "Aucun capteur"
        case 1: return sensors[0].room
        default: return "Moyenne de \(sensors.count) capteurs"
        }
    }

    nonisolated private static func formatTemperature(_ celsius: Double) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))))
    }

    /// Dashboard tile that opens the matching tab.
    private func tile<Content: View>(goTo tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        tile(action: { selectedTab = tab }, content: content)
    }

    private func tile<Content: View>(action: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
        }
        .buttonStyle(.plain)
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title3.bold())
            content()
        }
    }
}

/// Films and series side by side, with the same visual weight.
private struct MediaCountsCard: View {
    let counts: JellyfinCounts?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Médiathèque", systemImage: "film.stack.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.purple)
            if let counts {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    count(counts.movieCount, label: "films")
                    count(counts.seriesCount, label: "séries")
                }
            } else {
                Text("—")
                    .font(.largeTitle.bold())
                Text("Non configuré")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 16))
    }

    private func count(_ value: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.largeTitle.bold())
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Internet speed test, half the height of the other tiles and as wide as two of them.
private struct SpeedTestCard: View {
    @Environment(SpeedTestStore.self) private var speedTest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Internet", systemImage: "speedometer")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.indigo)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if speedTest.isRunning {
                    ProgressView()
                } else {
                    Button("Lancer le test", systemImage: "play.circle.fill") {
                        Task { await speedTest.run() }
                    }
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .foregroundStyle(.indigo)
                    .buttonStyle(.borderless)
                }
            }
            HStack(spacing: 0) {
                metric("Descendant", systemImage: "arrow.down", value: value(for: .download), unit: "Mb/s")
                metric("Montant", systemImage: "arrow.up", value: value(for: .upload), unit: "Mb/s")
                metric("Ping", systemImage: "timer", value: value(for: .ping), unit: "ms")
            }
            if let error = speedTest.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 16))
    }

    private var statusText: String {
        switch speedTest.phase {
        case .ping: "Latence…"
        case .download: "Débit descendant…"
        case .upload: "Débit montant…"
        case .idle: speedTest.lastResult.map { "Dernier test \($0.date.formatted(.relative(presentation: .named)))" } ?? "Jamais testé"
        }
    }

    /// Shows the live value for the phase in progress, the value just measured,
    /// or the last saved result when idle.
    private func value(for phase: SpeedTestStore.Phase) -> Double? {
        let last = speedTest.lastResult
        switch phase {
        case .download:
            if speedTest.phase == .download { return speedTest.liveMbps }
            return speedTest.isRunning ? speedTest.download : last?.downloadMbps
        case .upload:
            if speedTest.phase == .upload { return speedTest.liveMbps }
            return speedTest.isRunning ? speedTest.upload : last?.uploadMbps
        case .ping:
            return speedTest.isRunning ? speedTest.ping : last?.pingMilliseconds
        case .idle:
            return nil
        }
    }

    private func metric(_ title: LocalizedStringKey, systemImage: String, value: Double?, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
            Text(value.map { $0.formatted(.number.precision(.fractionLength($0 < 100 ? 1 : 0))) } ?? "—")
                .font(.title3.bold())
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(unit)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }
}

/// NAS disk usage, read through Jellyfin which mounts the NAS share.
private struct StorageCard: View {
    let storage: StorageSummary

    private var isLow: Bool { storage.usedFraction > 0.9 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("NAS", systemImage: "externaldrive.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.teal)
            Text(storage.free.formatted(.byteCount(style: .file)))
                .font(.largeTitle.bold())
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text("libres sur \(storage.total.formatted(.byteCount(style: .file)))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Gauge(value: storage.usedFraction) {
                EmptyView()
            }
            .gaugeStyle(.accessoryLinearCapacity)
            .tint(isLow ? .orange : .teal)
            .accessibilityLabel("Occupation du NAS")
            .accessibilityValue(storage.usedFraction.formatted(.percent.precision(.fractionLength(0))))
            if isLow {
                Label("Moins de 10 % libres", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 16))
    }
}

private struct SummaryCard: View {
    let title: LocalizedStringKey
    let symbol: String
    let tint: Color
    let value: String
    let caption: String
    let warning: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            Text(value)
                .font(.largeTitle.bold())
                .contentTransition(.numericText())
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
        .background(.background.secondary, in: .rect(cornerRadius: 16))
    }
}

#Preview {
    DashboardView(selectedTab: .constant(.dashboard))
        .environment(HomeKitStore())
        .environment(SmartHome(homeKit: HomeKitStore(), homeAssistant: HomeAssistantStore()))
        .environment(PortainerStore())
        .environment(JellyfinStore())
        .environment(AppleTVStore())
        .environment(SpeedTestStore())
}
