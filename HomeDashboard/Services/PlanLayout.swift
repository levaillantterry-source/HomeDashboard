import CoreGraphics
import Foundation
import Observation

/// Positions and visibility of accessories on the plan, set in edit mode and saved between launches.
@Observable
final class PlanLayout {
    private(set) var positions: [UUID: CGPoint] = [:]
    /// Accessories not shown on the plan (they stay in the list view).
    private(set) var hidden: Set<UUID> = []

    private static let storageKey = "plan.accessoryPositions"
    private static let hiddenKey = "plan.hiddenAccessories"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String: CGPoint].self, from: data) {
            positions = Dictionary(uniqueKeysWithValues: decoded.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
        }
        let hiddenIDs = UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? []
        hidden = Set(hiddenIDs.compactMap(UUID.init(uuidString:)))
    }

    func isHidden(_ accessoryID: UUID) -> Bool {
        hidden.contains(accessoryID)
    }

    func setHidden(_ isHidden: Bool, _ accessoryID: UUID) {
        if isHidden {
            hidden.insert(accessoryID)
        } else {
            hidden.remove(accessoryID)
        }
        UserDefaults.standard.set(hidden.map(\.uuidString).sorted(), forKey: Self.hiddenKey)
    }

    func position(of accessoryID: UUID) -> CGPoint? {
        positions[accessoryID]
    }

    func move(_ accessoryID: UUID, to point: CGPoint) {
        positions[accessoryID] = point
    }

    /// Writes the positions; called when a drag ends rather than on every move.
    func save() {
        let encoded = Dictionary(uniqueKeysWithValues: positions.map { ($0.key.uuidString, $0.value) })
        UserDefaults.standard.set(try? JSONEncoder().encode(encoded), forKey: Self.storageKey)
    }

    /// Back to the default layout: automatic positions, nothing hidden.
    func reset() {
        positions = [:]
        hidden = []
        UserDefaults.standard.removeObject(forKey: Self.storageKey)
        UserDefaults.standard.removeObject(forKey: Self.hiddenKey)
    }
}
