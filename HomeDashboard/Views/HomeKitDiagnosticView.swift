import SwiftUI

/// Lists everything HomeKit exposes to the app, to check what is (or isn't) available,
/// e.g. the HomePod's temperature sensor.
struct HomeKitDiagnosticView: View {
    @Environment(HomeKitStore.self) private var store
    @State private var homes: [HomeDiagnostic] = []
    @State private var isLoading = false
    @State private var searchText = ""

    var body: some View {
        List {
            if isLoading {
                ProgressView("Lecture de toutes les valeurs…")
            }
            ForEach(homes) { home in
                Section("Maison « \(home.name) »") {
                    LabeledContent("Concentrateur", value: home.hubState)
                    LabeledContent("Pièces", value: "\(home.rooms.count)")
                    LabeledContent("Accessoires", value: "\(home.accessories.count)")
                }

                Section("Capteurs température / humidité") {
                    if home.climateServices.isEmpty {
                        Text("Aucun capteur exposé à l'app")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(home.climateServices, id: \.self) { Text($0).font(.callout) }
                }

                Section("Tous les accessoires") {
                    ForEach(filtered(home.accessories)) { accessory in
                        DisclosureGroup {
                            Text("\(accessory.manufacturer) \(accessory.model) · micrologiciel \(accessory.firmware)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(accessory.services) { service in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(service.name) — \(service.type)")
                                        .font(.callout.weight(.semibold))
                                    ForEach(service.characteristics) { characteristic in
                                        LabeledContent(characteristic.name, value: characteristic.value)
                                            .font(.caption)
                                    }
                                }
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(accessory.name)
                                Text("\(accessory.room) · \(accessory.category)\(accessory.isReachable ? "" : " · injoignable")\(accessory.isBridged ? " · via pont" : "")")
                                    .font(.caption)
                                    .foregroundStyle(accessory.isReachable ? Color.secondary : Color.red)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Diagnostic HomeKit")
        .searchable(text: $searchText, prompt: "Filtrer les accessoires")
        .toolbar {
            ToolbarItem {
                ShareLink(item: HomeKitStore.report(homes)) {
                    Label("Partager le rapport", systemImage: "square.and.arrow.up")
                }
                .disabled(homes.isEmpty)
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        homes = await store.diagnostics(readValues: true)
        isLoading = false
    }

    private func filtered(_ accessories: [AccessoryDiagnostic]) -> [AccessoryDiagnostic] {
        guard !searchText.isEmpty else { return accessories }
        return accessories.filter {
            $0.name.localizedStandardContains(searchText) || $0.room.localizedStandardContains(searchText) || $0.category.localizedStandardContains(searchText)
        }
    }
}
