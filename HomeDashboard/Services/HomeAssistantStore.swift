import CryptoKit
import Foundation
import Observation

// MARK: - API models

nonisolated struct HAState: Decodable, Sendable {
    let entityID: String
    let state: String
    let attributes: Attributes

    nonisolated struct Attributes: Decodable, Sendable {
        let friendlyName: String?
        let deviceClass: String?
        let unit: String?
        let mediaTitle: String?
        /// Relative URL of the current image, e.g. "/api/media_player_proxy/…?token=…".
        let entityPicture: String?

        enum CodingKeys: String, CodingKey {
            case friendlyName = "friendly_name", deviceClass = "device_class", unit = "unit_of_measurement"
            case mediaTitle = "media_title", entityPicture = "entity_picture"
        }
    }

    var domain: String { String(entityID.prefix { $0 != "." }) }

    enum CodingKeys: String, CodingKey {
        case entityID = "entity_id", state, attributes
    }
}

nonisolated enum HomeAssistantError: LocalizedError {
    case invalidResponse
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "Réponse invalide de Home Assistant."
        case .http(401), .http(403): "Jeton Home Assistant refusé."
        case .http(let code): "Home Assistant a répondu avec le code \(code)."
        }
    }
}

// MARK: - Client

/// Home Assistant REST API (`/api/...`), authenticated with a long-lived access token.
nonisolated struct HomeAssistantClient: Sendable {
    let baseURL: URL
    let token: String
    var session: URLSession = .shared

    nonisolated struct Config: Decodable, Sendable {
        let locationName: String
        let version: String

        enum CodingKeys: String, CodingKey {
            case locationName = "location_name", version
        }
    }

    func config() async throws -> Config {
        try JSONDecoder().decode(Config.self, from: try await send("api/config"))
    }

    func states() async throws -> [HAState] {
        try JSONDecoder().decode([HAState].self, from: try await send("api/states"))
    }

    /// Area of every entity that has one, via a template (the REST API has no area endpoint).
    func areas() async throws -> [String: String] {
        let template = """
        {% set ns = namespace(items=[]) %}{% for s in states %}{% set a = area_name(s.entity_id) %}\
        {% if a %}{% set ns.items = ns.items + [[s.entity_id, a]] %}{% endif %}{% endfor %}{{ ns.items | tojson }}
        """
        let data = try await send("api/template", body: ["template": template])
        let pairs = try JSONDecoder().decode([[String]].self, from: data)
        return Dictionary(pairs.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }, uniquingKeysWith: { first, _ in first })
    }

    /// Entity ids belonging to one integration, e.g. "ps4_goldhen" whose entities have generic names.
    func integrationEntities(_ domain: String) async throws -> [String] {
        let data = try await send("api/template", body: ["template": "{{ integration_entities('\(domain)') | tojson }}"])
        return try JSONDecoder().decode([String].self, from: data)
    }

    func callService(domain: String, service: String, entityID: String, data: [String: String] = [:]) async throws {
        _ = try await send("api/services/\(domain)/\(service)", body: data.merging(["entity_id": entityID]) { _, new in new })
    }

    private func send(_ path: String, body: [String: String]? = nil) async throws -> Data {
        var request = URLRequest(url: baseURL.appending(path: path), timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HomeAssistantError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw HomeAssistantError.http(http.statusCode) }
        return data
    }
}

// MARK: - Store

/// Home Assistant entities shown next to HomeKit accessories.
/// Only entities assigned to an area appear (Home Assistant creates many technical
/// entities, e.g. the Freebox's internal temperatures); every scene is listed.
@Observable
final class HomeAssistantStore {
    private(set) var accessories: [HomeAccessory] = []
    private(set) var scenes: [HomeScene] = []
    private(set) var lastUpdate: Date?
    /// PS5 seen through the ps5-hass integration, if installed.
    private(set) var ps5: PS5Snapshot?
    /// PS4 seen through the PS4 GoldHEN integration, if installed.
    private(set) var ps4: PS4Snapshot?
    /// Its entities have generic names ("sensor.current_game"), so they're resolved once by integration.
    @ObservationIgnored private var ps4EntityIDs: [String] = []
    var errorMessage: String?

    /// State of the PS5 as reported by ps5-hass (media_player + a few sensors).
    struct PS5Snapshot {
        let playerID: String
        /// Entity id without domain, shared by the integration's entities (e.g. "salon_ps5").
        let baseName: String
        /// "playing", "idle", "on", "standby" or "off".
        let state: String
        let runningTitle: String?
        let coverPath: String?
        let cpuTemperature: Double?
        let socPower: Double?

        var isOn: Bool { ["playing", "idle", "on"].contains(state) }
    }

    /// State of the PS4 as reported by the GoldHEN integration (klog and telemetry).
    struct PS4Snapshot {
        let currentGame: String?
        let cpuTemperature: Double?
        let totalPower: Double?
        let firmware: String?
    }

    var isConfigured: Bool { makeClient() != nil }

    @ObservationIgnored private var areas: [String: String] = [:]
    @ObservationIgnored private var areasFetchedAt: Date?

    private static let switchableDomains: Set<String> = ["light", "switch", "fan", "input_boolean", "media_player"]
    private static let offStates: Set<String> = ["off", "standby", "unavailable", "unknown"]

    func refresh() async {
        guard let client = makeClient() else {
            accessories = []
            scenes = []
            return
        }
        do {
            // Areas rarely change: refetch them every 5 minutes.
            if areasFetchedAt.map({ Date.now.timeIntervalSince($0) > 300 }) ?? true {
                areas = try await client.areas()
                areasFetchedAt = .now
            }
            let states = try await client.states()
            if ps4EntityIDs.isEmpty {
                ps4EntityIDs = (try? await client.integrationEntities("ps4_goldhen")) ?? []
            }
            ps5 = Self.ps5Snapshot(in: states)
            ps4 = Self.ps4Snapshot(in: states, entityIDs: ps4EntityIDs)
            accessories = states.compactMap(accessory(from:)).sorted { ($0.room, $0.name) < ($1.room, $1.name) }
            scenes = states.filter { $0.domain == "scene" }.map { state in
                HomeScene(id: Self.uuid(for: state.entityID),
                          name: state.attributes.friendlyName ?? state.entityID,
                          homeAssistantEntityID: state.entityID)
            }
            errorMessage = nil
            lastUpdate = .now
        } catch {
            if !error.isCancellation { errorMessage = error.localizedDescription }
        }
    }

    func setPower(_ isOn: Bool, entityID: String) async {
        guard let client = makeClient() else { return }
        let domain = String(entityID.prefix { $0 != "." })
        do {
            try await client.callService(domain: domain, service: isOn ? "turn_on" : "turn_off", entityID: entityID)
        } catch {
            errorMessage = error.localizedDescription
        }
        // Home Assistant applies the change asynchronously; give it a moment before reading back.
        try? await Task.sleep(for: .milliseconds(600))
        await refresh()
    }

    func run(_ scene: HomeScene) async {
        guard let client = makeClient(), let entityID = scene.homeAssistantEntityID else { return }
        do {
            try await client.callService(domain: "scene", service: "turn_on", entityID: entityID)
        } catch {
            errorMessage = error.localizedDescription
        }
        try? await Task.sleep(for: .milliseconds(600))
        await refresh()
    }

    // MARK: - PS5 (ps5-hass)

    /// Starts a game by title id; ps5-hass closes the running one first.
    func launchPS5(titleID: String) async {
        guard let ps5 else { return }
        await perform(domain: "media_player", service: "play_media", entityID: ps5.playerID,
                      data: ["media_content_id": titleID, "media_content_type": "game"])
    }

    /// Presses one of the integration's buttons: "close_app", "rest_mode" or "power_off".
    func pressPS5(_ action: String) async {
        guard let ps5 else { return }
        await perform(domain: "button", service: "press", entityID: "button.\(ps5.baseName)_\(action)")
    }

    /// Full URL of the running game's cover (the path carries its own access token).
    var ps5CoverURL: URL? {
        guard let path = ps5?.coverPath, let client = makeClient() else { return nil }
        return URL(string: path, relativeTo: client.baseURL)?.absoluteURL
    }

    private func perform(domain: String, service: String, entityID: String, data: [String: String] = [:]) async {
        guard let client = makeClient() else { return }
        do {
            try await client.callService(domain: domain, service: service, entityID: entityID, data: data)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        try? await Task.sleep(for: .seconds(2))
        await refresh()
    }

    private static func ps4Snapshot(in states: [HAState], entityIDs: [String]) -> PS4Snapshot? {
        guard !entityIDs.isEmpty else { return nil }
        let owned = states.filter { entityIDs.contains($0.entityID) }
        func entity(_ suffix: String) -> HAState? {
            owned.first { $0.entityID.hasSuffix(".\(suffix)") || $0.entityID.hasSuffix("_\(suffix)") }
        }
        func number(_ suffix: String) -> Double? { entity(suffix).flatMap { Double($0.state) } }
        // "unknown" and "unavailable" mean the console isn't reporting: nothing to show.
        func text(_ suffix: String) -> String? {
            guard let state = entity(suffix)?.state, !["unknown", "unavailable", ""].contains(state) else { return nil }
            return state
        }
        return PS4Snapshot(
            currentGame: text("current_game"),
            cpuTemperature: number("cpu_temperature"),
            totalPower: number("total_power"),
            firmware: text("firmware_version")
        )
    }

    private static func ps5Snapshot(in states: [HAState]) -> PS5Snapshot? {
        guard let player = states.first(where: { $0.domain == "media_player" && $0.entityID.contains("ps5") }) else { return nil }
        let base = String(player.entityID.dropFirst("media_player.".count))
        func number(_ suffix: String) -> Double? {
            states.first { $0.entityID == "sensor.\(base)_\(suffix)" }.flatMap { Double($0.state) }
        }
        return PS5Snapshot(
            playerID: player.entityID,
            baseName: base,
            state: player.state,
            runningTitle: player.attributes.mediaTitle,
            coverPath: player.attributes.entityPicture,
            cpuTemperature: number("cpu_temperature"),
            socPower: number("soc_power")
        )
    }

    func testConnection() async -> String {
        guard let client = makeClient() else { return "Home Assistant n'est pas configuré." }
        do {
            let config = try await client.config()
            areasFetchedAt = nil
            await refresh()
            return "Connecté à « \(config.locationName) » (Home Assistant \(config.version)) : \(accessories.count) appareil(s) dans des pièces, \(scenes.count) scène(s)."
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Mapping

    private func accessory(from state: HAState) -> HomeAccessory? {
        guard let room = areas[state.entityID] else { return nil }
        let deviceClass = state.attributes.deviceClass
        let isSwitchable = Self.switchableDomains.contains(state.domain)
        let isTemperature = state.domain == "sensor" && deviceClass == "temperature"
        let isHumidity = state.domain == "sensor" && deviceClass == "humidity"
        guard isSwitchable || isTemperature || isHumidity else { return nil }

        var temperature = isTemperature ? Double(state.state) : nil
        if let value = temperature, state.attributes.unit == "°F" {
            temperature = (value - 32) * 5 / 9
        }
        return HomeAccessory(
            id: Self.uuid(for: state.entityID),
            name: state.attributes.friendlyName ?? state.entityID,
            room: room,
            symbol: Self.symbol(domain: state.domain, deviceClass: deviceClass),
            isReachable: state.state != "unavailable",
            isOn: isSwitchable ? !Self.offStates.contains(state.state) : nil,
            temperature: temperature,
            humidity: isHumidity ? Double(state.state) : nil,
            homeAssistantEntityID: state.entityID
        )
    }

    private static func symbol(domain: String, deviceClass: String?) -> String {
        switch (domain, deviceClass) {
        case ("light", _): "lightbulb.fill"
        case ("switch", "outlet"): "powerplug.fill"
        case ("switch", _), ("input_boolean", _): "switch.2"
        case ("fan", _): "fan.fill"
        case ("media_player", "tv"): "tv.fill"
        case ("media_player", "speaker"): "hifispeaker.fill"
        case ("media_player", "receiver"): "hifireceiver.fill"
        case ("media_player", _): "play.tv.fill"
        case ("sensor", "temperature"): "thermometer.medium"
        case ("sensor", "humidity"): "humidity.fill"
        default: "circle.grid.2x2.fill"
        }
    }

    /// Stable UUID for an entity, so plan positions and hidden scenes survive restarts.
    nonisolated static func uuid(for entityID: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data("homeassistant:\(entityID)".utf8)))
        return UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                           digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
    }

    private func makeClient() -> HomeAssistantClient? {
        guard let urlString = UserDefaults.standard.string(forKey: SettingsKey.homeAssistantURL),
              let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)),
              url.scheme != nil,
              let token = KeychainStore.string(for: SettingsKey.homeAssistantToken) else { return nil }
        let remote = RemoteAccess.shared
        return HomeAssistantClient(baseURL: remote.baseURL(local: url, service: .homeAssistant) ?? url, token: token, session: remote.session)
    }
}
