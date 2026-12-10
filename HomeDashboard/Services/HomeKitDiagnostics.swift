import Foundation
import HomeKit

/// Everything HomeKit exposes to the app, flattened for display and sharing.
struct HomeDiagnostic: Identifiable {
    let id: UUID
    let name: String
    let hubState: String
    let rooms: [String]
    let accessories: [AccessoryDiagnostic]
    /// Result of `HMHome.servicesWithTypes` for temperature and humidity sensors:
    /// a direct way to check whether a sensor (e.g. a HomePod's) is visible anywhere.
    let climateServices: [String]
}

struct AccessoryDiagnostic: Identifiable {
    let id: UUID
    let name: String
    let room: String
    let category: String
    let manufacturer: String
    let model: String
    let firmware: String
    let isReachable: Bool
    let isBridged: Bool
    let services: [ServiceDiagnostic]
}

struct ServiceDiagnostic: Identifiable {
    let id: UUID
    let name: String
    let type: String
    let characteristics: [CharacteristicDiagnostic]
}

struct CharacteristicDiagnostic: Identifiable {
    let id: UUID
    let name: String
    let value: String
}

extension HomeKitStore {
    /// Collects every home, accessory, service and characteristic visible to the app.
    /// With `readValues`, reads each readable characteristic of reachable accessories first.
    func diagnostics(readValues: Bool) async -> [HomeDiagnostic] {
        start()
        guard let homes = homeManager?.homes else { return [] }

        if readValues {
            let characteristics = homes
                .flatMap(\.accessories)
                .filter(\.isReachable)
                .flatMap(\.services)
                .flatMap(\.characteristics)
                .filter { $0.properties.contains(HMCharacteristicPropertyReadable) }
            for characteristic in characteristics {
                try? await characteristic.readValue()
            }
        }

        return homes.map { home in
            let climateTypes = [HMServiceTypeTemperatureSensor, HMServiceTypeHumiditySensor]
            return HomeDiagnostic(
                id: home.uniqueIdentifier,
                name: home.name,
                hubState: Self.describe(home.homeHubState),
                rooms: home.rooms.map(\.name).sorted(),
                accessories: home.accessories.map(Self.diagnostic(for:)).sorted { ($0.room, $0.name) < ($1.room, $1.name) },
                climateServices: (home.servicesWithTypes(climateTypes) ?? []).map { service in
                    let value = service.characteristics
                        .first { [HMCharacteristicTypeCurrentTemperature, HMCharacteristicTypeCurrentRelativeHumidity].contains($0.characteristicType) }
                        .map { Self.describe($0.value) } ?? "—"
                    return "\(service.accessory?.name ?? "?") › \(service.name) (\(service.localizedDescription)) = \(value)"
                }
            )
        }
    }

    /// Plain-text version of the diagnostics, to share or paste.
    static func report(_ homes: [HomeDiagnostic]) -> String {
        var lines = ["Diagnostic HomeKit — \(Date.now.formatted(date: .abbreviated, time: .shortened))", ""]
        if homes.isEmpty { lines.append("Aucune maison visible par l'app.") }
        for home in homes {
            lines.append("# Maison « \(home.name) » — concentrateur : \(home.hubState)")
            lines.append("Pièces : \(home.rooms.joined(separator: ", "))")
            lines.append("Capteurs température/humidité trouvés : \(home.climateServices.isEmpty ? "aucun" : "")")
            lines += home.climateServices.map { "  - \($0)" }
            lines.append("Accessoires (\(home.accessories.count)) :")
            for accessory in home.accessories {
                lines.append("")
                lines.append("## \(accessory.name) [\(accessory.room)] — \(accessory.category)\(accessory.isReachable ? "" : " — INJOIGNABLE")\(accessory.isBridged ? " — via pont" : "")")
                lines.append("   \(accessory.manufacturer) \(accessory.model), micrologiciel \(accessory.firmware)")
                for service in accessory.services {
                    lines.append("   • \(service.name) (\(service.type))")
                    lines += service.characteristics.map { "       \($0.name) = \($0.value)" }
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func diagnostic(for accessory: HMAccessory) -> AccessoryDiagnostic {
        AccessoryDiagnostic(
            id: accessory.uniqueIdentifier,
            name: accessory.name,
            room: accessory.room?.name ?? "Sans pièce",
            category: accessory.category.localizedDescription,
            manufacturer: accessory.manufacturer ?? "?",
            model: accessory.model ?? "?",
            firmware: accessory.firmwareVersion ?? "?",
            isReachable: accessory.isReachable,
            isBridged: accessory.isBridged,
            services: accessory.services.map { service in
                ServiceDiagnostic(
                    id: service.uniqueIdentifier,
                    name: service.name,
                    type: service.localizedDescription,
                    characteristics: service.characteristics.map { characteristic in
                        CharacteristicDiagnostic(
                            id: characteristic.uniqueIdentifier,
                            name: characteristic.localizedDescription,
                            value: describe(characteristic.value)
                        )
                    }
                )
            }
        )
    }

    private static func describe(_ value: Any?) -> String {
        switch value {
        case nil: "—"
        case let data as Data: "<\(data.count) octets>"
        case let number as NSNumber: number.stringValue
        case let value?: String(describing: value)
        }
    }

    private static func describe(_ state: HMHomeHubState) -> String {
        switch state {
        case .connected: "connecté"
        case .disconnected: "déconnecté"
        case .notAvailable: "aucun"
        @unknown default: "inconnu"
        }
    }
}
