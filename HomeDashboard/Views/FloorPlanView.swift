import SwiftUI
import simd

/// 3D view of a floor with its HomeKit accessories.
/// Drag to orbit (360°) and tilt the camera, pinch to zoom, double-tap to reset.
/// In edit mode, accessories can be dragged to where they really are.
struct FloorPlanView: View {
    @Environment(SmartHome.self) private var home
    let plan: FloorPlan
    let isEditing: Bool
    @Bindable var layout: PlanLayout

    /// Owned by the parent so every floor keeps the same viewpoint.
    @Binding var camera: PlanCamera
    /// Camera when the current gesture started.
    @State private var gestureStart: PlanCamera?

    /// Accessory icons float above the floor, on a pin.
    private static let markerHeight = 1.1

    var body: some View {
        GeometryReader { geometry in
            let projector = PlanProjector(plan: plan, camera: camera, size: geometry.size)
            let placed = placedAccessories.filter { isEditing || !layout.isHidden($0.accessory.id) }
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    drawScene(in: &context, projector: projector)
                    drawPins(placed, in: &context, projector: projector)
                }
                ForEach(plan.rooms.filter(\.showsLabel)) { room in
                    RoomLabel(room: room, accessories: accessories(in: room))
                        .position(projector.project(room.anchor, z: 0.05))
                }
                ForEach(placed) { item in
                    let point = SIMD3(item.position.x, item.position.y, Self.markerHeight)
                    AccessoryMarker(accessory: item.accessory, isEditing: isEditing,
                                    isHidden: layout.isHidden(item.accessory.id)) { hidden in
                        withAnimation { layout.setHidden(hidden, item.accessory.id) }
                    }
                        .scaleEffect(min(max(projector.perspectiveScale(at: point), 0.75), 1.25))
                        .position(projector.project(point))
                        .gesture(isEditing ? moveGesture(for: item.accessory, projector: projector) : nil)
                }
            }
            .contentShape(.rect)
            .gesture(orbitGesture)
            .simultaneousGesture(zoomGesture)
            .onTapGesture(count: 2) {
                withAnimation { camera = .default }
            }
        }
        .coordinateSpace(.named(Self.space))
        .aspectRatio(1, contentMode: .fit)
        .clipped()
    }

    private static let space = "floorPlan"

    // MARK: - Gestures

    private var orbitGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let start = gestureStart ?? camera
                gestureStart = start
                camera.yaw = start.yaw - value.translation.width * 0.01
                camera.pitch = min(max(start.pitch + value.translation.height * 0.006, PlanCamera.pitchRange.lowerBound),
                                   PlanCamera.pitchRange.upperBound)
            }
            .onEnded { _ in gestureStart = nil }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = gestureStart ?? camera
                gestureStart = start
                camera.zoom = min(max(start.zoom * value.magnification, PlanCamera.zoomRange.lowerBound),
                                  PlanCamera.zoomRange.upperBound)
            }
            .onEnded { _ in gestureStart = nil }
    }

    /// Moves an accessory to the plan point under the finger, at the icons' height.
    private func moveGesture(for accessory: HomeAccessory, projector: PlanProjector) -> some Gesture {
        // A small minimum distance leaves taps to the marker (hide / show).
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { value in
                guard let point = projector.planPoint(at: value.location, z: Self.markerHeight) else { return }
                layout.move(accessory.id, to: CGPoint(x: min(max(point.x, 0.2), plan.width - 0.2),
                                                      y: min(max(point.y, 0.2), plan.depth - 0.2)))
            }
            .onEnded { _ in layout.save() }
    }

    // MARK: - Accessories

    private struct PlacedAccessory: Identifiable {
        let accessory: HomeAccessory
        let position: CGPoint
        var id: UUID { accessory.id }
    }

    private func accessories(in room: PlanRoom) -> [HomeAccessory] {
        home.accessories.filter { FloorPlan.normalized($0.room) == FloorPlan.normalized(room.homeKitRoom) }
    }

    /// Saved position if the accessory was moved, otherwise rows of three below the room label.
    private var placedAccessories: [PlacedAccessory] {
        plan.rooms.flatMap { room -> [PlacedAccessory] in
            let accessories = accessories(in: room)
            let columns = max(min(3, accessories.count), 1)
            return accessories.enumerated().map { index, accessory in
                if let saved = layout.position(of: accessory.id) {
                    return PlacedAccessory(accessory: accessory, position: saved)
                }
                let column = Double(index % columns)
                let row = Double(index / columns)
                let x = room.anchor.x + (column - Double(columns - 1) / 2) * 1.1
                let y = room.anchor.y + 0.9 + row * 1.0
                return PlacedAccessory(accessory: accessory, position: CGPoint(x: x, y: y))
            }
        }
    }

    // MARK: - Drawing

    /// Painter's algorithm: ground first, then the remaining visible faces from far to near.
    private func drawScene(in context: inout GraphicsContext, projector: PlanProjector) {
        let cameraPosition = projector.cameraPosition
        let light = simd_normalize(SIMD3(-0.4, -0.6, 1.0))

        let visible = plan.faces(cameraPosition: cameraPosition).filter { face in
            let center = face.points.reduce(SIMD3(0, 0, 0), +) / Double(face.points.count)
            return simd_dot(face.normal, cameraPosition - center) > 0
        }
        let sorted = visible.map { face in
            (face, face.points.map(projector.depth).reduce(0, +) / Double(face.points.count))
        }
        .sorted { lhs, rhs in
            if lhs.0.isGround != rhs.0.isGround { return lhs.0.isGround }
            return lhs.1 > rhs.1
        }

        for (face, _) in sorted {
            var path = Path()
            path.addLines(face.points.map(projector.project))
            path.closeSubpath()
            if face.isWall {
                // Nearly transparent walls: mostly the edges show.
                context.fill(path, with: .color(.gray.opacity(0.07)))
                context.stroke(path, with: .color(.primary.opacity(0.55)), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
                continue
            }
            // Lambert shading: faces turned away from the light get darker.
            let shade = 0.35 * (1 - max(simd_dot(face.normal, light), 0))
            context.fill(path, with: .color(face.color.opacity(face.opacity)))
            context.fill(path, with: .color(.black.opacity(shade)))
            context.stroke(path, with: .color(.black.opacity(0.18)), lineWidth: 0.5)
        }
    }

    private func drawPins(_ placed: [PlacedAccessory], in context: inout GraphicsContext, projector: PlanProjector) {
        for item in placed where !layout.isHidden(item.accessory.id) {
            var pin = Path()
            pin.move(to: projector.project(item.position, z: 0))
            pin.addLine(to: projector.project(item.position, z: Self.markerHeight))
            context.stroke(pin, with: .color(.secondary.opacity(0.7)), lineWidth: 1)
            let foot = projector.project(item.position, z: 0)
            context.fill(Path(ellipseIn: CGRect(x: foot.x - 3, y: foot.y - 1.5, width: 6, height: 3)),
                         with: .color(.black.opacity(0.35)))
        }
    }
}

extension FloorPlan {
    /// Room names are compared without case or accents ("entrée" == "Entree").
    static func normalized(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespaces)
    }

    /// HomeKit accessories whose room isn't on this plan.
    func unplacedAccessories(_ accessories: [HomeAccessory]) -> [HomeAccessory] {
        let names = Set(rooms.map { Self.normalized($0.homeKitRoom) })
        return accessories.filter { !names.contains(Self.normalized($0.room)) }
    }
}

private struct RoomLabel: View {
    let room: PlanRoom
    let accessories: [HomeAccessory]

    private var temperature: Double? {
        let values = accessories.filter(\.isReachable).compactMap(\.temperature)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(room.name)
                .font(.caption.weight(.semibold))
            if let temperature {
                Text(Measurement(value: temperature, unit: UnitTemperature.celsius)
                    .formatted(.measurement(width: .narrow, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1)))))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
        .background(.regularMaterial.opacity(0.6), in: .capsule)
        .fixedSize()
        .allowsHitTesting(false)
    }
}

/// Accessory icon on the plan. Outside edit mode, tapping toggles it when it has an on/off state;
/// in edit mode, tapping hides or shows it on the plan.
private struct AccessoryMarker: View {
    @Environment(SmartHome.self) private var home
    let accessory: HomeAccessory
    let isEditing: Bool
    let isHidden: Bool
    let setHidden: (Bool) -> Void
    @State private var toggleCount = 0

    private var isOn: Bool { accessory.isOn == true }
    private var canToggle: Bool { !isEditing && accessory.isOn != nil && accessory.isReachable }

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: isEditing ? (isHidden ? "eye.slash" : "arrow.up.and.down.and.arrow.left.and.right") : accessory.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isOn && !isEditing ? Color.black : Color.primary)
                .frame(width: 30, height: 30)
                .background(isOn && !isEditing ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.regularMaterial), in: .circle)
                .overlay(
                    Circle().strokeBorder(
                        isEditing ? Color.accentColor : (accessory.isReachable ? Color.secondary.opacity(0.3) : Color.red),
                        lineWidth: isEditing || !accessory.isReachable ? 2 : 0.5
                    )
                )
                .shadow(color: isOn && !isEditing ? .yellow.opacity(0.9) : .black.opacity(0.2), radius: isOn ? 10 : 2)
            Text(accessory.name)
                .font(.system(size: 9, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: 70)
                .padding(.horizontal, 3)
                .background(.regularMaterial.opacity(0.7), in: .capsule)
        }
        .opacity(isEditing && isHidden ? 0.4 : 1)
        .contentShape(.rect)
        .onTapGesture {
            if isEditing {
                toggleCount += 1
                setHidden(!isHidden)
                return
            }
            guard canToggle, let isOn = accessory.isOn else { return }
            toggleCount += 1
            Task { await home.setPower(!isOn, for: accessory) }
        }
        .contextMenu {
            if !isEditing {
                Button("Masquer sur le plan", systemImage: "eye.slash") { setHidden(true) }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: toggleCount)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessory.name)
        .accessibilityValue(isEditing && isHidden ? "Masqué sur le plan" : (accessory.isReachable ? (accessory.isOn.map { $0 ? "Allumé" : "Éteint" } ?? "") : "Injoignable"))
        .accessibilityAddTraits(canToggle || isEditing ? .isButton : [])
    }
}

#Preview {
    FloorPlanView(plan: .groundFloor, isEditing: false, layout: PlanLayout(), camera: .constant(.default))
        .padding()
        .environment(SmartHome(homeKit: HomeKitStore(), homeAssistant: HomeAssistantStore()))
}

#Preview("Étage") {
    FloorPlanView(plan: .upperFloor, isEditing: false, layout: PlanLayout(), camera: .constant(.default))
        .padding()
        .environment(SmartHome(homeKit: HomeKitStore(), homeAssistant: HomeAssistantStore()))
}
