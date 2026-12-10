import Foundation
import Observation

/// Single entry point for the house: HomeKit accessories and Home Assistant entities
/// together, with commands routed to the system each one comes from.
@Observable
final class SmartHome {
    let homeKit: HomeKitStore
    let homeAssistant: HomeAssistantStore

    init(homeKit: HomeKitStore, homeAssistant: HomeAssistantStore) {
        self.homeKit = homeKit
        self.homeAssistant = homeAssistant
    }

    var accessories: [HomeAccessory] {
        (homeKit.accessories + homeAssistant.accessories).sorted { ($0.room, $0.name) < ($1.room, $1.name) }
    }

    var scenes: [HomeScene] {
        (homeKit.scenes + homeAssistant.scenes).sorted { $0.name < $1.name }
    }

    /// Something to show: HomeKit is ready, or Home Assistant has entities.
    var hasContent: Bool {
        homeKit.status == .ready || !homeAssistant.accessories.isEmpty || !homeAssistant.scenes.isEmpty
    }

    var unreachableCount: Int { accessories.filter { !$0.isReachable }.count }

    /// Reachable accessories reporting a temperature, from both sources.
    var temperatureSensors: [HomeAccessory] {
        accessories.filter { $0.isReachable && $0.temperature != nil }
    }

    /// Average of all reported temperatures, in °C.
    var averageTemperature: Double? {
        let values = temperatureSensors.compactMap(\.temperature)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    func setPower(_ isOn: Bool, for accessory: HomeAccessory) async {
        if let entityID = accessory.homeAssistantEntityID {
            await homeAssistant.setPower(isOn, entityID: entityID)
        } else {
            await homeKit.setPower(isOn, for: accessory.id)
        }
    }

    func run(_ scene: HomeScene) async {
        if scene.homeAssistantEntityID != nil {
            await homeAssistant.run(scene)
        } else {
            await homeKit.run(scene)
        }
    }

    func refresh() async {
        async let homeKitRefresh: Void = homeKit.refresh()
        async let homeAssistantRefresh: Void = homeAssistant.refresh()
        _ = await (homeKitRefresh, homeAssistantRefresh)
    }
}
