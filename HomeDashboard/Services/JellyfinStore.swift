import Foundation
import Observation

// MARK: - API models

nonisolated struct JellyfinItem: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let type: String
    let productionYear: Int?
    let overview: String?
    let runTimeTicks: Int64?
    let communityRating: Double?
    let officialRating: String?
    let seriesName: String?
    let seriesId: String?
    let seasonId: String?
    let parentIndexNumber: Int?
    let indexNumber: Int?
    let imageTags: [String: String]?
    let seriesPrimaryImageTag: String?
    let path: String?
    let userData: UserData?

    nonisolated struct UserData: Decodable, Hashable, Sendable {
        let playedPercentage: Double?
        let played: Bool?
        let playbackPositionTicks: Int64?
    }

    var isPlayable: Bool { type == "Movie" || type == "Episode" || type == "Video" }
    var isFolder: Bool { type == "Series" || type == "Season" }

    /// "S01E02" for episodes.
    var episodeCode: String? {
        guard type == "Episode", let season = parentIndexNumber, let episode = indexNumber else { return nil }
        return String(format: "S%02dE%02d", season, episode)
    }

    var displayTitle: String {
        if type == "Episode", let seriesName { return seriesName }
        if type == "Season", let seriesName { return "\(seriesName) – \(name)" }
        return name
    }

    var subtitle: String? {
        if let episodeCode { return "\(episodeCode) · \(name)" }
        return productionYear.map(String.init)
    }

    /// File name in a style Infuse recognizes ("Title (2010).mkv", "Series S01E02.mkv"),
    /// so it shows the right title and finds the right metadata.
    var infuseFileName: String {
        let fileExtension = path.map { URL(filePath: $0).pathExtension }.flatMap { $0.isEmpty ? nil : $0 } ?? "mkv"
        let base: String
        if type == "Episode", let seriesName, let episodeCode {
            base = "\(seriesName) \(episodeCode)"
        } else if let productionYear {
            base = "\(name) (\(productionYear))"
        } else {
            base = name
        }
        // Slashes and colons would be read as path separators.
        let cleaned = base.replacing("/", with: "-").replacing(":", with: "")
        return "\(cleaned).\(fileExtension)"
    }

    var duration: Duration? {
        // Jellyfin ticks are 100 ns.
        runTimeTicks.map { .seconds(Double($0) / 10_000_000) }
    }

    /// Where playback stopped last time, if the item was started but not finished.
    var resumePosition: Duration? {
        guard let ticks = userData?.playbackPositionTicks, ticks > 0 else { return nil }
        return .seconds(Double(ticks) / 10_000_000)
    }

    var progress: Double? {
        guard let percentage = userData?.playedPercentage, percentage > 0 else { return nil }
        return percentage / 100
    }
}

nonisolated struct JellyfinUser: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let policy: Policy?

    nonisolated struct Policy: Decodable, Hashable, Sendable {
        let isAdministrator: Bool?
    }
}

nonisolated struct JellyfinCounts: Decodable, Sendable {
    let movieCount: Int
    let seriesCount: Int
    let episodeCount: Int
}

/// Disk usage of the volumes holding the libraries (`/System/Info/Storage`, admin key required).
nonisolated struct JellyfinSystemStorage: Decodable, Sendable {
    let libraries: [Library]

    nonisolated struct Library: Decodable, Sendable {
        let name: String
        let folders: [Folder]
    }

    nonisolated struct Folder: Decodable, Sendable {
        let path: String
        let freeSpace: Int64
        let usedSpace: Int64
        let deviceId: String?
    }
}

/// Free/used space of the NAS, summed over distinct volumes.
struct StorageSummary {
    let free: Int64
    let used: Int64

    var total: Int64 { free + used }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

nonisolated private struct QueryResult: Decodable, Sendable {
    let items: [JellyfinItem]
}

nonisolated enum JellyfinError: LocalizedError {
    case invalidResponse
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "Réponse invalide de Jellyfin."
        case .http(401), .http(403): "Clé d'API Jellyfin refusée."
        case .http(let code): "Jellyfin a répondu avec le code \(code)."
        }
    }
}

// MARK: - Client

nonisolated struct JellyfinClient: Sendable {
    let baseURL: URL
    let apiKey: String
    var session: URLSession = .shared

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        // Jellyfin uses PascalCase keys ("ProductionYear" -> productionYear).
        decoder.keyDecodingStrategy = .custom { path in
            let key = path.last!.stringValue
            return CamelCaseKey(stringValue: key.prefix(1).lowercased() + key.dropFirst())
        }
        return decoder
    }()

    func users() async throws -> [JellyfinUser] {
        try await get("Users")
    }

    func storage() async throws -> JellyfinSystemStorage {
        try await get("System/Info/Storage")
    }

    func counts(userID: String) async throws -> JellyfinCounts {
        try await get("Items/Counts", ["userId": userID])
    }

    func latest(userID: String) async throws -> [JellyfinItem] {
        try await get("Items/Latest", ["userId": userID, "limit": "20", "groupItems": "true", "fields": "Overview,Path"])
    }

    func resume(userID: String) async throws -> [JellyfinItem] {
        let result: QueryResult = try await get("UserItems/Resume", ["userId": userID, "limit": "12", "mediaTypes": "Video", "fields": "Overview,Path"])
        return result.items
    }

    func items(ofType type: String, userID: String) async throws -> [JellyfinItem] {
        let result: QueryResult = try await get("Items", [
            "userId": userID,
            "includeItemTypes": type,
            "recursive": "true",
            "sortBy": "SortName",
            "sortOrder": "Ascending",
            "fields": "Overview,Path"
        ])
        return result.items
    }

    func episodes(seriesID: String, seasonID: String?, userID: String) async throws -> [JellyfinItem] {
        var query = ["userId": userID, "fields": "Overview,Path"]
        query["seasonId"] = seasonID
        let result: QueryResult = try await get("Shows/\(seriesID)/Episodes", query)
        return result.items
    }

    func imageURL(itemID: String, tag: String, maxHeight: Int) -> URL {
        baseURL
            .appending(path: "Items/\(itemID)/Images/Primary")
            .appending(queryItems: [
                URLQueryItem(name: "tag", value: tag),
                URLQueryItem(name: "maxHeight", value: String(maxHeight)),
                URLQueryItem(name: "quality", value: "90")
            ])
    }

    /// Direct-play URL of the original file. This endpoint doesn't require the API key.
    func streamURL(itemID: String) -> URL {
        baseURL
            .appending(path: "Videos/\(itemID)/stream")
            .appending(queryItems: [URLQueryItem(name: "static", value: "true")])
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        var url = baseURL.appending(path: path)
        if !query.isEmpty {
            url.append(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(
            #"MediaBrowser Client="HomeDashboard", Device="iOS", DeviceId="home-dashboard", Version="1.0", Token="\#(apiKey)""#,
            forHTTPHeaderField: "Authorization"
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.invalidResponse }
        guard http.statusCode == 200 else { throw JellyfinError.http(http.statusCode) }
        return try Self.decoder.decode(T.self, from: data)
    }
}

nonisolated private struct CamelCaseKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        nil
    }
}

// MARK: - Store

@Observable
final class JellyfinStore {
    private(set) var movies: [JellyfinItem] = []
    private(set) var series: [JellyfinItem] = []
    private(set) var latest: [JellyfinItem] = []
    private(set) var resume: [JellyfinItem] = []
    private(set) var counts: JellyfinCounts?
    private(set) var storage: StorageSummary?
    private(set) var users: [JellyfinUser] = []
    private(set) var isLoading = false
    var errorMessage: String?

    var isConfigured: Bool { makeClient() != nil }

    func refresh() async {
        guard let client = makeClient() else {
            errorMessage = nil
            return
        }
        isLoading = true
        defer { isLoading = false }

        do {
            // API keys aren't tied to a user, so user-specific data (progress, latest) needs a user ID.
            users = try await client.users()
            guard let userID = resolveUserID() else {
                errorMessage = "Aucun utilisateur Jellyfin trouvé."
                return
            }

            async let movies = client.items(ofType: "Movie", userID: userID)
            async let series = client.items(ofType: "Series", userID: userID)
            async let latest = client.latest(userID: userID)
            async let resume = client.resume(userID: userID)
            async let counts = client.counts(userID: userID)

            (self.movies, self.series, self.latest, self.resume, self.counts) = try await (movies, series, latest, resume, counts)
            errorMessage = nil
            // Optional: needs an admin key, and must not break the library if it fails.
            if let storage = try? await client.storage() {
                self.storage = Self.summarize(storage)
            }
        } catch {
            if !error.isCancellation { errorMessage = error.localizedDescription }
        }
    }

    func episodes(for item: JellyfinItem) async -> [JellyfinItem] {
        guard let client = makeClient(), let userID = resolveUserID() else { return [] }
        let seriesID = item.type == "Series" ? item.id : item.seriesId
        guard let seriesID else { return [] }
        do {
            return try await client.episodes(seriesID: seriesID, seasonID: item.type == "Season" ? item.id : nil, userID: userID)
        } catch {
            if !error.isCancellation { errorMessage = error.localizedDescription }
            return []
        }
    }

    /// Poster for the item; episodes fall back to their series poster.
    func posterURL(for item: JellyfinItem, maxHeight: Int = 450) -> URL? {
        guard let client = makeClient() else { return nil }
        if item.type == "Episode", let seriesID = item.seriesId, let tag = item.seriesPrimaryImageTag {
            return client.imageURL(itemID: seriesID, tag: tag, maxHeight: maxHeight)
        }
        guard let tag = item.imageTags?["Primary"] else { return nil }
        return client.imageURL(itemID: item.id, tag: tag, maxHeight: maxHeight)
    }

    /// Episode thumbnail (falls back to the poster).
    func thumbnailURL(for item: JellyfinItem) -> URL? {
        guard let client = makeClient(), let tag = item.imageTags?["Primary"] else { return posterURL(for: item) }
        return client.imageURL(itemID: item.id, tag: tag, maxHeight: 240)
    }

    /// Infuse play link. `resume` starts at the position saved in Jellyfin, if any.
    /// `onHomeDevice`: played by a device at home (the Apple TV), which always uses the local address.
    func infuseURL(for item: JellyfinItem, resume: Bool = false, onHomeDevice: Bool = false) -> URL? {
        guard item.isPlayable, let stream = streamURL(for: item, onHomeDevice: onHomeDevice) else { return nil }
        // The nested URL must be fully encoded to survive as a query parameter.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encodedURL = stream.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedFileName = item.infuseFileName.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        // Without "filename", Infuse names the video after the last URL component ("stream").
        var link = "infuse://x-callback-url/play?url=\(encodedURL)&filename=\(encodedFileName)"
        if resume, let position = item.resumePosition {
            link += "&position=\(Int(position.components.seconds))"
        }
        return URL(string: link)
    }

    /// Away from home, Infuse can't present the client certificate: streams go through
    /// video.<domain>, which only lets through stream URLs carrying the secret key.
    private func streamURL(for item: JellyfinItem, onHomeDevice: Bool) -> URL? {
        let remote = RemoteAccess.shared
        if remote.isRemote, !onHomeDevice, let video = remote.baseURL(local: nil, service: .video), let key = remote.videoKey {
            return video
                .appending(path: "Videos/\(item.id)/stream")
                .appending(queryItems: [URLQueryItem(name: "static", value: "true"), URLQueryItem(name: "key", value: key)])
        }
        return makeClient(local: true)?.streamURL(itemID: item.id)
    }

    /// Films and Séries live on the same NAS volume: count each volume once.
    private static func summarize(_ storage: JellyfinSystemStorage) -> StorageSummary? {
        var volumes: [String: JellyfinSystemStorage.Folder] = [:]
        for folder in storage.libraries.flatMap(\.folders) {
            volumes[folder.deviceId ?? folder.path] = folder
        }
        guard !volumes.isEmpty else { return nil }
        return StorageSummary(
            free: volumes.values.reduce(0) { $0 + $1.freeSpace },
            used: volumes.values.reduce(0) { $0 + $1.usedSpace }
        )
    }

    private func resolveUserID() -> String? {
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: SettingsKey.jellyfinUserID), users.contains(where: { $0.id == stored }) {
            return stored
        }
        let user = users.first { $0.policy?.isAdministrator == true } ?? users.first
        defaults.set(user?.id, forKey: SettingsKey.jellyfinUserID)
        return user?.id
    }

    /// `local`: ignore remote access, e.g. for links played by the Apple TV at home.
    private func makeClient(local: Bool = false) -> JellyfinClient? {
        guard let urlString = UserDefaults.standard.string(forKey: SettingsKey.jellyfinURL),
              let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)),
              url.scheme != nil,
              let apiKey = KeychainStore.string(for: SettingsKey.jellyfinAPIKey) else { return nil }
        let remote = RemoteAccess.shared
        let base = local ? url : (remote.baseURL(local: url, service: .jellyfin) ?? url)
        return JellyfinClient(baseURL: base, apiKey: apiKey, session: remote.session)
    }
}
