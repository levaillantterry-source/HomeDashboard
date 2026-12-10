import Foundation
import Observation

/// Client of the `atv-bridge` service running on the server, which wakes the Apple TV
/// and opens an Infuse link on it through pyatv.
nonisolated struct AppleTVBridge: Sendable {
    let baseURL: URL
    let token: String
    var session: URLSession = .shared

    nonisolated struct Status: Decodable, Sendable {
        let name: String
        let power: String
        let canLaunchApps: Bool
    }

    /// Bridge configured in Settings, if any; through bridge.<domain> when away from home.
    @MainActor
    static func fromSettings() -> AppleTVBridge? {
        guard let urlString = UserDefaults.standard.string(forKey: SettingsKey.appleTVBridgeURL),
              let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)),
              url.scheme != nil,
              let token = KeychainStore.string(for: SettingsKey.appleTVBridgeToken) else { return nil }
        let remote = RemoteAccess.shared
        return AppleTVBridge(baseURL: remote.baseURL(local: url, service: .bridge) ?? url, token: token, session: remote.session)
    }

    /// Memory and load of the server the bridge runs on.
    func system() async throws -> ServerStats {
        let data = try await send(URLRequest(url: baseURL.appending(path: "system"), timeoutInterval: 10))
        return try JSONDecoder().decode(ServerStats.self, from: data)
    }

    /// Has the server download a PS3 package from GitHub and returns its LAN address for webMAN.
    func stagePS3Package(_ url: URL) async throws -> URL {
        var request = URLRequest(url: baseURL.appending(path: "ps3/stage"), timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["url": url.absoluteString])
        let data = try await send(request)
        struct Staged: Decodable { let url: URL }
        return try JSONDecoder().decode(Staged.self, from: data).url
    }

    /// Wake-on-LAN magic packet, broadcast by the server on the home network.
    func wake(mac: String) async throws {
        var request = URLRequest(url: baseURL.appending(path: "wake"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["mac": mac])
        _ = try await send(request)
    }

    nonisolated struct PlayStationStatus: Decodable, Sendable {
        /// "on", "standby", "off" or "unknown".
        let state: String
        let name: String?
        let systemVersion: String?
    }

    /// PS4/PS5 state through Sony's Remote Play discovery, queried by the server.
    func playStationStatus(host: String, isPS4: Bool = false) async throws -> PlayStationStatus {
        var url = baseURL.appending(path: "playstation/status")
        url.append(queryItems: [URLQueryItem(name: "host", value: host), URLQueryItem(name: "model", value: isPS4 ? "ps4" : "ps5")])
        let data = try await send(URLRequest(url: url, timeoutInterval: 10))
        return try JSONDecoder().decode(PlayStationStatus.self, from: data)
    }

    /// Games installed on the PS4, listed by the bridge over the GoldHEN FTP server.
    func ps4Games(host: String) async throws -> [PlayStationGame] {
        struct Response: Decodable {
            let games: [Game]
            struct Game: Decodable {
                let titleID: String
                let titleName: String
                let version: String?
                let isHomebrew: Bool
                enum CodingKeys: String, CodingKey {
                    case titleID = "title_id", titleName = "title_name", version, isHomebrew = "is_homebrew"
                }
            }
        }
        var url = baseURL.appending(path: "ps4/games")
        url.append(queryItems: [URLQueryItem(name: "host", value: host)])
        let data = try await send(URLRequest(url: url, timeoutInterval: 60))
        return try JSONDecoder().decode(Response.self, from: data).games
            .map { PlayStationGame(titleID: $0.titleID, name: $0.titleName, version: $0.version, isHomebrew: $0.isHomebrew) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The token travels in the query: AsyncImage cannot set a header.
    func ps4IconURL(host: String, titleID: String) -> URL {
        var url = baseURL.appending(path: "ps4/icon")
        url.append(queryItems: [
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "title_id", value: titleID),
            URLQueryItem(name: "token", value: token),
        ])
        return url
    }

    func status() async throws -> Status {
        let data = try await send(URLRequest(url: baseURL.appending(path: "status"), timeoutInterval: 20))
        return try JSONDecoder().decode(Status.self, from: data)
    }

    func send(_ command: RemoteCommand) async throws {
        var request = URLRequest(url: baseURL.appending(path: "remote"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["command": command.rawValue])
        _ = try await send(request)
    }

    func play(_ infuseURL: URL) async throws {
        var request = URLRequest(url: baseURL.appending(path: "play"), timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["url": infuseURL.absoluteString])
        _ = try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppleTVError.invalidResponse }
        guard http.statusCode == 200 else {
            throw AppleTVError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }
}

/// Remote commands accepted by the bridge's `/remote` endpoint.
nonisolated enum RemoteCommand: String, Sendable {
    case up, down, left, right, select, menu, home
    case playPause = "play_pause"
    case skipForward = "skip_forward"
    case skipBackward = "skip_backward"
    case volumeUp = "volume_up"
    case volumeDown = "volume_down"
}

nonisolated enum AppleTVError: LocalizedError {
    case invalidResponse
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "Réponse invalide du relais Apple TV."
        case .http(401, _): "Jeton du relais Apple TV refusé."
        case .http(let code, let message): message.isEmpty ? "Le relais Apple TV a répondu avec le code \(code)." : message
        }
    }
}

@Observable
final class AppleTVStore {
    private(set) var isSending = false
    var errorMessage: String?
    /// Last remote error, shown inside the remote panel rather than as an alert.
    private(set) var remoteError: String?

    var isConfigured: Bool { makeBridge() != nil }

    /// Returns `true` when the Apple TV accepted the command.
    @discardableResult
    func play(_ infuseURL: URL) async -> Bool {
        guard let bridge = makeBridge() else { return false }
        isSending = true
        defer { isSending = false }
        do {
            try await bridge.play(infuseURL)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func send(_ command: RemoteCommand) async {
        guard let bridge = makeBridge() else { return }
        do {
            try await bridge.send(command)
            remoteError = nil
        } catch {
            remoteError = error.localizedDescription
        }
    }

    func testConnection() async -> String {
        guard let bridge = makeBridge() else { return "Relais non configuré." }
        do {
            let status = try await bridge.status()
            let power = status.power == "On" ? "allumée" : "en veille"
            return status.canLaunchApps
                ? "Connecté : \(status.name), \(power)."
                : "Connecté à \(status.name), mais l'ouverture d'apps n'est pas disponible. L'association Companion est-elle faite ?"
        } catch {
            return error.localizedDescription
        }
    }

    private func makeBridge() -> AppleTVBridge? {
        AppleTVBridge.fromSettings()
    }
}
