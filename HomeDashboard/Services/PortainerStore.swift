import Foundation
import Observation

// MARK: - API models

nonisolated struct PortainerEndpoint: Decodable, Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    /// 1 = up, 2 = down.
    let status: Int

    var isUp: Bool { status == 1 }

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", status = "Status"
    }
}

nonisolated struct DockerContainer: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let names: [String]
    let image: String
    let state: String
    let status: String
    let ports: [Port]?

    nonisolated struct Port: Decodable, Hashable, Sendable {
        let privatePort: Int?
        let publicPort: Int?
        let type: String?

        enum CodingKeys: String, CodingKey {
            case privatePort = "PrivatePort", publicPort = "PublicPort", type = "Type"
        }
    }

    /// Port of the web interface: the lowest TCP port published on the host.
    /// Containers on the host network publish nothing, so their address has to be set by hand.
    var webPort: Int? {
        ports?.compactMap { $0.type == "tcp" ? $0.publicPort : nil }.min()
    }

    var displayName: String {
        names.first.map { String($0.drop { $0 == "/" }) } ?? String(id.prefix(12))
    }

    var isRunning: Bool { state == "running" }
    var isUnhealthy: Bool { status.contains("unhealthy") }

    enum CodingKeys: String, CodingKey {
        case id = "Id", names = "Names", image = "Image", state = "State", status = "Status", ports = "Ports"
    }
}

nonisolated struct ContainerStats: Decodable, Sendable {
    let memoryStats: MemoryStats

    nonisolated struct MemoryStats: Decodable, Sendable {
        let usage: Int64?
        let stats: [String: Int64]?
    }

    enum CodingKeys: String, CodingKey {
        case memoryStats = "memory_stats"
    }
}

nonisolated enum ContainerAction: String, Sendable {
    case start, stop, restart
}

nonisolated enum PortainerError: LocalizedError {
    case notConfigured
    case invalidResponse
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Portainer n'est pas configuré."
        case .invalidResponse: "Réponse invalide de Portainer."
        case .http(401), .http(403): "Clé d'API Portainer refusée."
        case .http(let code): "Portainer a répondu avec le code \(code)."
        }
    }
}

// MARK: - Client

/// Talks to the Portainer API, which proxies the Docker Engine API of every environment.
nonisolated struct PortainerClient: Sendable {
    let baseURL: URL
    let apiKey: String
    let session: URLSession

    /// `session`: use this one instead (remote access through Caddy, which has a valid certificate).
    init(baseURL: URL, apiKey: String, allowSelfSigned: Bool, session customSession: URLSession? = nil) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        if let customSession {
            session = customSession
        } else if allowSelfSigned, let host = baseURL.host() {
            session = URLSession(configuration: .ephemeral, delegate: SelfSignedTrustDelegate(host: host), delegateQueue: nil)
        } else {
            session = URLSession(configuration: .ephemeral)
        }
    }

    func endpoints() async throws -> [PortainerEndpoint] {
        try await get("api/endpoints")
    }

    func containers(endpointID: Int) async throws -> [DockerContainer] {
        try await get("api/endpoints/\(endpointID)/docker/containers/json", query: [URLQueryItem(name: "all", value: "1")])
    }

    /// Memory used by a running container, like `docker stats`: usage minus the
    /// reclaimable file cache (cgroup v2 "inactive_file", v1 "total_inactive_file").
    func memoryUsage(containerID: String, endpointID: Int) async throws -> Int64? {
        let stats: ContainerStats = try await get(
            "api/endpoints/\(endpointID)/docker/containers/\(containerID)/stats",
            query: [URLQueryItem(name: "stream", value: "false"), URLQueryItem(name: "one-shot", value: "true")]
        )
        guard let usage = stats.memoryStats.usage else { return nil }
        let cache = stats.memoryStats.stats?["inactive_file"] ?? stats.memoryStats.stats?["total_inactive_file"] ?? 0
        return max(usage - cache, 0)
    }

    func perform(_ action: ContainerAction, containerID: String, endpointID: Int) async throws {
        var request = request(for: "api/endpoints/\(endpointID)/docker/containers/\(containerID)/\(action.rawValue)")
        request.httpMethod = "POST"
        let (_, response) = try await session.data(for: request)
        // 304 means the container was already in the requested state.
        try validate(response, accepting: [204, 304])
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let (data, response) = try await session.data(for: request(for: path, query: query))
        try validate(response, accepting: [200])
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func request(for path: String, query: [URLQueryItem] = []) -> URLRequest {
        var url = baseURL.appending(path: path)
        if !query.isEmpty {
            url.append(queryItems: query)
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        return request
    }

    private func validate(_ response: URLResponse, accepting codes: Set<Int>) throws {
        guard let http = response as? HTTPURLResponse else { throw PortainerError.invalidResponse }
        guard codes.contains(http.statusCode) else { throw PortainerError.http(http.statusCode) }
    }
}

/// Accepts a self-signed certificate, but only for the configured Portainer host.
nonisolated final class SelfSignedTrustDelegate: NSObject, URLSessionDelegate, Sendable {
    private let host: String

    init(host: String) {
        self.host = host
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == host,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}

extension Error {
    /// True when the task was cancelled (pull-to-refresh replaced, app went to the background…).
    /// Those aren't real failures and shouldn't be shown to the user.
    nonisolated var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}

// MARK: - Store

struct DockerEnvironment: Identifiable {
    let endpoint: PortainerEndpoint
    var containers: [DockerContainer]
    var errorMessage: String?

    var id: Int { endpoint.id }
}

@Observable
final class PortainerStore {
    private(set) var environments: [DockerEnvironment] = []
    private(set) var isLoading = false
    private(set) var lastUpdate: Date?
    private(set) var busyContainerIDs: Set<String> = []
    /// Memory used by each running container, by container ID.
    private(set) var memoryUsage: [String: Int64] = [:]

    var totalContainerMemory: Int64 { memoryUsage.values.reduce(0, +) }
    var errorMessage: String?

    var allContainers: [DockerContainer] { environments.flatMap(\.containers) }
    var runningCount: Int { allContainers.filter(\.isRunning).count }
    var problemContainers: [DockerContainer] { allContainers.filter { !$0.isRunning || $0.isUnhealthy } }

    var isConfigured: Bool { makeClient() != nil }

    func refresh() async {
        guard let client = makeClient() else {
            environments = []
            errorMessage = nil
            return
        }
        isLoading = true
        defer { isLoading = false }

        do {
            let endpoints = try await client.endpoints()
            var result: [DockerEnvironment] = []
            // Each environment is loaded independently so one offline host doesn't hide the others.
            for endpoint in endpoints.sorted(by: { $0.name < $1.name }) {
                do {
                    let containers = try await client.containers(endpointID: endpoint.id)
                    result.append(DockerEnvironment(endpoint: endpoint, containers: containers.sorted { $0.displayName < $1.displayName }))
                } catch {
                    // A cancelled refresh keeps the previous data instead of showing partial results.
                    if error.isCancellation { return }
                    result.append(DockerEnvironment(endpoint: endpoint, containers: [], errorMessage: error.localizedDescription))
                }
            }
            environments = result
            errorMessage = nil
            lastUpdate = .now
            memoryUsage = await Self.memoryUsage(of: result, client: client)
        } catch {
            if error.isCancellation { return }
            errorMessage = error.localizedDescription
        }
    }

    /// One stats request per running container, in parallel; failures are skipped.
    private static func memoryUsage(of environments: [DockerEnvironment], client: PortainerClient) async -> [String: Int64] {
        await withTaskGroup(of: (String, Int64?).self) { group in
            for environment in environments {
                for container in environment.containers where container.isRunning {
                    group.addTask {
                        (container.id, try? await client.memoryUsage(containerID: container.id, endpointID: environment.id))
                    }
                }
            }
            var usage: [String: Int64] = [:]
            for await (id, bytes) in group {
                if let bytes { usage[id] = bytes }
            }
            return usage
        }
    }

    func perform(_ action: ContainerAction, on container: DockerContainer, in environment: DockerEnvironment) async {
        guard let client = makeClient() else { return }
        busyContainerIDs.insert(container.id)
        defer { busyContainerIDs.remove(container.id) }
        do {
            try await client.perform(action, containerID: container.id, endpointID: environment.id)
        } catch {
            errorMessage = error.localizedDescription
        }
        await refresh()
    }

    /// Address of a container's web interface: the one set by hand, else its published port
    /// on the server that runs Portainer.
    func webURL(for container: DockerContainer) -> URL? {
        if let custom = Self.customWebURL(for: container) { return custom }
        guard let port = container.webPort,
              let urlString = UserDefaults.standard.string(forKey: SettingsKey.portainerURL),
              let host = URL(string: urlString.trimmingCharacters(in: .whitespaces))?.host() else { return nil }
        return URL(string: "http://\(host):\(port)")
    }

    nonisolated static func customWebURL(for container: DockerContainer) -> URL? {
        let saved = UserDefaults.standard.string(forKey: webURLKey(for: container))?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return saved.isEmpty ? nil : URL(string: saved)
    }

    nonisolated static func setCustomWebURL(_ address: String, for container: DockerContainer) {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        let defaults = UserDefaults.standard
        if trimmed.isEmpty {
            defaults.removeObject(forKey: webURLKey(for: container))
        } else {
            defaults.set(trimmed, forKey: webURLKey(for: container))
        }
    }

    /// Keyed by name rather than by identifier: the identifier changes when a container is recreated.
    nonisolated static func webURLKey(for container: DockerContainer) -> String {
        "\(SettingsKey.dockerWebURLPrefix)\(container.displayName)"
    }

    private func makeClient() -> PortainerClient? {
        let defaults = UserDefaults.standard
        guard let urlString = defaults.string(forKey: SettingsKey.portainerURL),
              let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)),
              url.scheme != nil,
              let apiKey = KeychainStore.string(for: SettingsKey.portainerAPIKey) else { return nil }
        let remote = RemoteAccess.shared
        if remote.isRemote, let remoteURL = remote.baseURL(local: url, service: .portainer) {
            return PortainerClient(baseURL: remoteURL, apiKey: apiKey, allowSelfSigned: false, session: remote.session)
        }
        return PortainerClient(
            baseURL: url,
            apiKey: apiKey,
            allowSelfSigned: defaults.bool(forKey: SettingsKey.portainerAllowSelfSigned)
        )
    }
}
