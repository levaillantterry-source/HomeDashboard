import Foundation
import HomeKit
import Observation

/// Snapshot of a HomeKit accessory or Home Assistant entity, suitable for display in SwiftUI.
struct HomeAccessory: Identifiable, Hashable {
    let id: UUID
    let name: String
    let room: String
    let symbol: String
    let isReachable: Bool
    /// `nil` when the accessory has no on/off state.
    let isOn: Bool?
    let temperature: Double?
    let humidity: Double?
    /// Set for Home Assistant entities, `nil` for HomeKit accessories.
    var homeAssistantEntityID: String? = nil
}

struct HomeScene: Identifiable, Hashable {
    let id: UUID
    let name: String
    /// Set for Home Assistant scenes, `nil` for HomeKit ones.
    var homeAssistantEntityID: String? = nil
}

@Observable
final class HomeKitStore: NSObject {
    enum Status {
        case idle, loading, unauthorized, noHome, ready
    }

    private(set) var status: Status = .idle
    private(set) var homeName = ""
    private(set) var accessories: [HomeAccessory] = []
    private(set) var scenes: [HomeScene] = []
    var errorMessage: String?

    var poweredOnCount: Int { accessories.filter { $0.isOn == true }.count }
    var unreachableCount: Int { accessories.filter { !$0.isReachable }.count }

    /// Reachable accessories reporting a temperature.
    var temperatureSensors: [HomeAccessory] {
        accessories.filter { $0.isReachable && $0.temperature != nil }
    }

    /// Average of all reported temperatures, in °C.
    var averageTemperature: Double? {
        let values = temperatureSensors.compactMap(\.temperature)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    @ObservationIgnored private var manager: HMHomeManager?

    /// Read-only access for the diagnostics screen.
    var homeManager: HMHomeManager? { manager }
    @ObservationIgnored private var home: HMHome?

    /// Characteristics read and observed for the dashboard.
    private static let observedTypes: Set<String> = [
        HMCharacteristicTypePowerState,
        HMCharacteristicTypeActive,
        HMCharacteristicTypeCurrentTemperature,
        HMCharacteristicTypeCurrentRelativeHumidity
    ]

    /// Creating the home manager triggers the HomeKit permission prompt, so it is done lazily.
    func start() {
        guard manager == nil else { return }
        status = .loading
        let manager = HMHomeManager()
        manager.delegate = self
        self.manager = manager
    }

    func refresh() async {
        guard home != nil else { return }
        await readValues()
    }

    func setPower(_ isOn: Bool, for accessoryID: UUID) async {
        guard let accessory = home?.accessories.first(where: { $0.uniqueIdentifier == accessoryID }),
              let characteristic = Self.powerCharacteristic(of: accessory) else { return }
        do {
            // "Active" (televisions, receivers) takes 0/1, "Power State" a Boolean.
            if characteristic.characteristicType == HMCharacteristicTypeActive {
                try await characteristic.writeValue(isOn ? HMCharacteristicValueActivationState.active.rawValue
                                                         : HMCharacteristicValueActivationState.inactive.rawValue)
            } else {
                try await characteristic.writeValue(isOn)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        rebuildSnapshot()
    }

    func run(_ scene: HomeScene) async {
        guard let home, let actionSet = home.actionSets.first(where: { $0.uniqueIdentifier == scene.id }) else { return }
        do {
            try await home.executeActionSet(actionSet)
        } catch {
            errorMessage = error.localizedDescription
        }
        await readValues()
    }

    // MARK: - Private

    private func reload() {
        guard let manager else { return }
        let authorization = manager.authorizationStatus
        if authorization.contains(.determined), !authorization.contains(.authorized) {
            status = .unauthorized
            return
        }
        guard let home = manager.homes.first else {
            status = .noHome
            return
        }
        self.home = home
        homeName = home.name
        home.accessories.forEach { $0.delegate = self }
        rebuildSnapshot()
        status = .ready
        Task { await readValues() }
    }

    /// Reads fresh values and subscribes to change notifications for the observed characteristics.
    private func readValues() async {
        guard let home else { return }
        let characteristics = home.accessories
            .filter(\.isReachable)
            .flatMap(\.services)
            .flatMap(\.characteristics)
            .filter { Self.observedTypes.contains($0.characteristicType) }

        for characteristic in characteristics {
            if characteristic.properties.contains(HMCharacteristicPropertyReadable) {
                try? await characteristic.readValue()
            }
            if characteristic.properties.contains(HMCharacteristicPropertySupportsEventNotification),
               !characteristic.isNotificationEnabled {
                try? await characteristic.enableNotification(true)
            }
        }
        rebuildSnapshot()
    }

    /// The characteristic that tells whether the accessory itself is on.
    /// Televisions and AV receivers use "Active" on their Television service; their other
    /// services (inputs, zones, mute…) may have power switches that don't reflect the device.
    /// Otherwise: the primary service's power state, then a light/outlet/switch/fan, then any.
    private static func powerCharacteristic(of accessory: HMAccessory) -> HMCharacteristic? {
        if let television = accessory.services.first(where: { $0.serviceType == HMServiceTypeTelevision }),
           let active = television.characteristics.first(where: { $0.characteristicType == HMCharacteristicTypeActive }) {
            return active
        }
        let powered = accessory.services.filter { service in
            service.characteristics.contains { $0.characteristicType == HMCharacteristicTypePowerState }
        }
        let powerServiceTypes: Set<String> = [HMServiceTypeLightbulb, HMServiceTypeOutlet, HMServiceTypeSwitch, HMServiceTypeFan]
        let service = powered.first(where: \.isPrimaryService)
            ?? powered.first(where: { powerServiceTypes.contains($0.serviceType) })
            ?? powered.first
        return service?.characteristics.first { $0.characteristicType == HMCharacteristicTypePowerState }
    }

    private static func isOn(_ characteristic: HMCharacteristic) -> Bool {
        guard let value = characteristic.value as? NSNumber else { return false }
        if characteristic.characteristicType == HMCharacteristicTypeActive {
            return value.intValue == HMCharacteristicValueActivationState.active.rawValue
        }
        return value.boolValue
    }

    private func rebuildSnapshot() {
        guard let home else { return }
        accessories = home.accessories.map { accessory in
            let characteristics = accessory.services.flatMap(\.characteristics)
            func number(_ type: String) -> NSNumber? {
                characteristics.first { $0.characteristicType == type }?.value as? NSNumber
            }
            let power = Self.powerCharacteristic(of: accessory)

            return HomeAccessory(
                id: accessory.uniqueIdentifier,
                name: accessory.name,
                room: accessory.room?.name ?? "Sans pièce",
                symbol: Self.symbol(for: accessory.category.categoryType),
                isReachable: accessory.isReachable,
                isOn: power.map { Self.isOn($0) },
                temperature: number(HMCharacteristicTypeCurrentTemperature)?.doubleValue,
                humidity: number(HMCharacteristicTypeCurrentRelativeHumidity)?.doubleValue
            )
        }
        .sorted { ($0.room, $0.name) < ($1.room, $1.name) }

        scenes = home.actionSets
            .map { HomeScene(id: $0.uniqueIdentifier, name: $0.name) }
            .sorted { $0.name < $1.name }
    }

    private static func symbol(for categoryType: String) -> String {
        switch categoryType {
        case HMAccessoryCategoryTypeLightbulb: "lightbulb.fill"
        case HMAccessoryCategoryTypeOutlet: "powerplug.fill"
        case HMAccessoryCategoryTypeSwitch, HMAccessoryCategoryTypeProgrammableSwitch: "switch.2"
        case HMAccessoryCategoryTypeThermostat: "thermometer.medium"
        case HMAccessoryCategoryTypeSensor: "sensor.fill"
        case HMAccessoryCategoryTypeFan, HMAccessoryCategoryTypeAirPurifier: "fan.fill"
        case HMAccessoryCategoryTypeDoorLock: "lock.fill"
        case HMAccessoryCategoryTypeGarageDoorOpener: "door.garage.closed"
        case HMAccessoryCategoryTypeWindowCovering: "blinds.vertical.closed"
        case HMAccessoryCategoryTypeIPCamera, HMAccessoryCategoryTypeVideoDoorbell: "video.fill"
        case HMAccessoryCategoryTypeSecuritySystem: "shield.lefthalf.filled"
        case HMAccessoryCategoryTypeBridge, HMAccessoryCategoryTypeRangeExtender: "point.3.connected.trianglepath.dotted"
        default: "house.fill"
        }
    }
}

extension HomeKitStore: HMHomeManagerDelegate {
    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        reload()
    }

    func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        reload()
    }
}

extension HomeKitStore: HMAccessoryDelegate {
    func accessory(_ accessory: HMAccessory, service: HMService, didUpdateValueFor characteristic: HMCharacteristic) {
        rebuildSnapshot()
    }

    func accessoryDidUpdateReachability(_ accessory: HMAccessory) {
        rebuildSnapshot()
    }
}
