import SwiftUI

struct HomeView: View {
    @Environment(HomeKitStore.self) private var homeKit
    @Environment(SmartHome.self) private var home
    /// IDs of hidden scenes, comma-separated.
    @AppStorage(SettingsKey.homeHiddenScenes) private var hiddenScenesStorage = ""
    @AppStorage(SettingsKey.homeShowsPlan) private var showsPlan = true
    @State private var isEditingPlan = false
    @State private var planLayout = PlanLayout()
    /// Not saved: the app always opens on the ground floor.
    @State private var floorIndex = 0
    /// +1 when going up, -1 when going down; drives the direction of the transition.
    @State private var floorDirection = 1
    @State private var planCamera = PlanCamera.default

    private var plan: FloorPlan {
        FloorPlan.floors[min(max(floorIndex, 0), FloorPlan.floors.count - 1)]
    }

    private var hiddenSceneIDs: Set<String> {
        Set(hiddenScenesStorage.split(separator: ",").map(String.init))
    }

    private var visibleScenes: [HomeScene] {
        home.scenes.filter { !hiddenSceneIDs.contains($0.id.uuidString) }
    }

    private var hiddenScenes: [HomeScene] {
        home.scenes.filter { hiddenSceneIDs.contains($0.id.uuidString) }
    }

    private var rooms: [(name: String, accessories: [HomeAccessory])] {
        Dictionary(grouping: home.accessories, by: \.room)
            .map { (name: $0.key, accessories: $0.value) }
            .sorted { $0.name < $1.name }
    }

    var body: some View {
        NavigationStack {
            Group {
                if home.hasContent {
                    if showsPlan { planView } else { list }
                } else {
                    placeholder
                }
            }
            .navigationTitle("Maison")
            .toolbar {
                if home.hasContent {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(showsPlan ? "Afficher la liste" : "Afficher le plan",
                               systemImage: showsPlan ? "list.bullet" : "map") {
                            withAnimation {
                                showsPlan.toggle()
                                isEditingPlan = false
                            }
                        }
                    }
                }
                if home.hasContent, showsPlan {
                    ToolbarItem {
                        Button(isEditingPlan ? "Terminé" : "Modifier") {
                            withAnimation { isEditingPlan.toggle() }
                        }
                        .fontWeight(isEditingPlan ? .semibold : .regular)
                    }
                }
                if home.hasContent, !showsPlan, !hiddenScenes.isEmpty {
                    ToolbarItem {
                        Menu("Scènes masquées", systemImage: "eye.slash") {
                            ForEach(hiddenScenes) { scene in
                                Button(scene.name, systemImage: "eye") { setHidden(false, scene) }
                            }
                            Divider()
                            Button("Tout réafficher", systemImage: "eye") {
                                withAnimation { hiddenScenesStorage = "" }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Shown while HomeKit isn't usable and Home Assistant has nothing to show either.
    @ViewBuilder
    private var placeholder: some View {
        switch homeKit.status {
        case .idle, .loading:
            ProgressView("Chargement de la maison…")
        case .unauthorized:
            ContentUnavailableView(
                "Accès refusé",
                systemImage: "house.slash",
                description: Text("Autorise l'accès à la Maison dans Réglages > Confidentialité > HomeKit, ou configure Home Assistant dans les Réglages de l'app.")
            )
        case .noHome, .ready:
            ContentUnavailableView(
                "Aucune maison",
                systemImage: "house",
                description: Text("Configure ta maison dans l'app Maison, ou Home Assistant dans les Réglages de l'app.")
            )
        }
    }

    private func setHidden(_ hidden: Bool, _ scene: HomeScene) {
        var ids = hiddenSceneIDs
        if hidden {
            ids.insert(scene.id.uuidString)
        } else {
            ids.remove(scene.id.uuidString)
        }
        withAnimation { hiddenScenesStorage = ids.sorted().joined(separator: ",") }
    }

    /// Not in a ScrollView: vertical drags on the plan tilt the camera.
    private var planView: some View {
        // Accessories whose room is on none of the floors.
        let unplaced = FloorPlan.floors.reduce(home.accessories) { remaining, floor in floor.unplacedAccessories(remaining) }
        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                FloorPlanView(plan: plan, isEditing: isEditingPlan, layout: planLayout, camera: $planCamera)
                    .id(plan.name)
                    .transition(floorTransition)
            }
            .background(.background.secondary, in: .rect(cornerRadius: 16))
            .clipShape(.rect(cornerRadius: 16))
                .overlay {
                    if isEditingPlan {
                        RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor, lineWidth: 2)
                    }
                }
                .overlay(alignment: .topLeading) {
                    Text(plan.name)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: .capsule)
                        .padding(10)
                        .contentTransition(.opacity)
                }
                .overlay(alignment: .topTrailing) { floorButtons }
            if isEditingPlan {
                Text("Fais glisser un appareil pour le placer, touche-le pour le masquer ou le réafficher sur le plan. Tout est enregistré.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Réinitialiser le plan", systemImage: "arrow.counterclockwise", role: .destructive) {
                    withAnimation { planLayout.reset() }
                }
                .font(.footnote)
            } else {
                Text("Glisse pour tourner autour de la maison et changer la hauteur de vue, pince pour zoomer, touche deux fois pour revenir à la vue de départ. Touche un appareil pour l'allumer ou l'éteindre, appui long pour le masquer.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !unplaced.isEmpty {
                let rooms = Set(unplaced.map(\.room)).sorted().joined(separator: ", ")
                Label("\(unplaced.count) appareil(s) dans des pièces absentes des plans : \(rooms). Ils restent visibles dans la liste.",
                      systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding()
    }

    /// Arrows to go up or down a floor; only the possible directions are shown.
    private var floorButtons: some View {
        let current = FloorPlan.floors.firstIndex { $0.name == plan.name } ?? 0
        return VStack(spacing: 8) {
            if current < FloorPlan.floors.count - 1 {
                floorButton("Monter à : \(FloorPlan.floors[current + 1].name)", systemImage: "arrow.up") {
                    goToFloor(current + 1)
                }
            }
            if current > 0 {
                floorButton("Descendre à : \(FloorPlan.floors[current - 1].name)", systemImage: "arrow.down") {
                    goToFloor(current - 1)
                }
            }
        }
        .padding(10)
        .sensoryFeedback(.selection, trigger: floorIndex)
    }

    /// Vertical travelling with a cross-fade: going up, the current floor slides down and fades
    /// while the upper one comes in from above; going down, the opposite.
    private var floorTransition: AnyTransition {
        .asymmetric(
            insertion: .offset(y: CGFloat(-floorDirection) * 90).combined(with: .opacity),
            removal: .offset(y: CGFloat(floorDirection) * 90).combined(with: .opacity)
        )
    }

    private func goToFloor(_ index: Int) {
        floorDirection = index > floorIndex ? 1 : -1
        // Change the floor on the next update, so the leaving floor already uses the new direction.
        Task { @MainActor in
            withAnimation(.smooth(duration: 0.6)) { floorIndex = index }
        }
    }

    private func floorButton(_ label: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(label, systemImage: systemImage, action: action)
        .labelStyle(.iconOnly)
        .font(.title3.weight(.semibold))
        .frame(width: 44, height: 44)
        .background(.regularMaterial, in: .circle)
        .buttonStyle(.plain)
    }

    private var list: some View {
        List {
            if !visibleScenes.isEmpty {
                Section {
                    ForEach(visibleScenes) { scene in
                        Button(scene.name, systemImage: "sparkles") {
                            Task { await home.run(scene) }
                        }
                        .swipeActions {
                            Button("Masquer", systemImage: "eye.slash") { setHidden(true, scene) }
                        }
                        .contextMenu {
                            Button("Masquer cette scène", systemImage: "eye.slash") { setHidden(true, scene) }
                        }
                    }
                } header: {
                    Text("Scènes")
                } footer: {
                    Text("Balaie une scène vers la gauche pour la masquer.")
                }
            }
            ForEach(rooms, id: \.name) { room in
                Section(room.name) {
                    ForEach(room.accessories) { accessory in
                        AccessoryRow(accessory: accessory)
                    }
                }
            }
        }
        .refreshable { await home.refresh() }
    }
}

private struct AccessoryRow: View {
    @Environment(SmartHome.self) private var home
    let accessory: HomeAccessory

    var body: some View {
        HStack {
            Image(systemName: accessory.symbol)
                .foregroundStyle(accessory.isOn == true ? .yellow : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading) {
                HStack(spacing: 4) {
                    Text(accessory.name)
                    if accessory.homeAssistantEntityID != nil {
                        Text("HA")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 4)
                            .background(.blue.opacity(0.15), in: .capsule)
                            .foregroundStyle(.blue)
                            .accessibilityLabel("Home Assistant")
                    }
                }
                if !accessory.isReachable {
                    Text("Injoignable")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if let details {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let isOn = accessory.isOn {
                Toggle(accessory.name, isOn: Binding(
                    get: { isOn },
                    set: { newValue in Task { await home.setPower(newValue, for: accessory) } }
                ))
                .labelsHidden()
                .disabled(!accessory.isReachable)
            }
        }
    }

    private var details: String? {
        let parts = [
            accessory.temperature.map { Measurement(value: $0, unit: UnitTemperature.celsius).formatted(.measurement(width: .narrow, numberFormatStyle: .number.precision(.fractionLength(1)))) },
            accessory.humidity.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0))) }
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
