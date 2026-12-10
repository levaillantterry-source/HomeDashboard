import Foundation
import Observation

/// Server memory and load, read by the bridge from the host's /proc.
nonisolated struct ServerStats: Decodable, Sendable {
    let memoryTotal: Int64
    /// Memory the system can give to programs, including reclaimable cache.
    let memoryAvailable: Int64
    let swapTotal: Int64
    let swapFree: Int64
    /// Load average over 1, 5 and 15 minutes.
    let load: [Double]
    let cpuCount: Int
    let uptime: Double

    var memoryUsed: Int64 { memoryTotal - memoryAvailable }
    var memoryFraction: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }
    var swapUsed: Int64 { swapTotal - swapFree }
}

@Observable
final class ServerStatsStore {
    private(set) var stats: ServerStats?
    private(set) var lastUpdate: Date?
    var errorMessage: String?

    var isConfigured: Bool { AppleTVBridge.fromSettings() != nil }

    func refresh() async {
        guard let bridge = AppleTVBridge.fromSettings() else {
            stats = nil
            return
        }
        do {
            stats = try await bridge.system()
            lastUpdate = .now
            errorMessage = nil
        } catch {
            if !error.isCancellation { errorMessage = error.localizedDescription }
        }
    }
}
