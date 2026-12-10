import Foundation
import Observation

// MARK: - PlayStation 3 (webMAN MOD)

nonisolated struct PS3Game: Identifiable, Hashable, Codable, Sendable {
    enum Platform: String, CaseIterable, Identifiable, Codable, Sendable {
        case ps3 = "PS3", ps2 = "PS2", ps1 = "PS1", psp = "PSP", other = "Autres"
        var id: String { rawValue }
    }

    /// Path as webMAN writes it in its links, e.g. "/dev_hdd0/GAMES/Army+of+Two-[BLES00168]".
    let path: String
    let title: String
    /// Cover path on the PS3's web server.
    let coverPath: String
    let platform: Platform

    var id: String { path }
}

/// Homebrew kept up to date from its GitHub releases.
nonisolated struct PS3Homebrew: Sendable, Hashable {
    let name: String
    /// GitHub repository "owner/name".
    let repository: String
    /// Regular expression matching the release asset to install (kept as text: Regex isn't Sendable).
    let assetPattern: String
    /// Installed version read from /dev_hdd0/game/<titleID>/PARAM.SFO; nil for webMAN (read from its pages).
    let titleID: String?
    /// webMAN replaces itself: the console must restart after installing.
    let needsRestart: Bool

    static let tracked: [PS3Homebrew] = [
        PS3Homebrew(name: "webMAN MOD", repository: "aldostools/webMAN-MOD",
                    assetPattern: #"^webMAN_MOD_[\d.]+_Installer\.pkg$"#, titleID: nil, needsRestart: true),
        PS3Homebrew(name: "IRISMAN", repository: "aldostools/IRISMAN",
                    assetPattern: #"^IRISMAN_[\d.]+\.pkg$"#, titleID: "IRISMAN00", needsRestart: false),
    ]

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.name == rhs.name }
    func hash(into hasher: inout Hasher) { hasher.combine(name) }
}

nonisolated struct PS3UpdateStatus: Identifiable, Sendable {
    let homebrew: PS3Homebrew
    let installed: String?
    let latest: String?
    let packageURL: URL?

    var id: String { homebrew.name }

    var isUpdateAvailable: Bool {
        guard let latest, packageURL != nil else { return false }
        guard let installed else { return true }
        return Self.compare(installed, latest) == .orderedAscending
    }

    /// Numeric comparison: "04.91" == "4.91", "1.47.48" < "1.47.50".
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let parts = { (text: String) in text.split { !$0.isNumber }.compactMap { Int($0) } }
        let lhs = parts(a), rhs = parts(b)
        for index in 0..<max(lhs.count, rhs.count) {
            let x = index < lhs.count ? lhs[index] : 0, y = index < rhs.count ? rhs[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}

/// An installed game, listed by ShadowMount Plus (PS5) or the GoldHEN FTP server (PS4).
nonisolated struct PlayStationGame: Identifiable, Hashable, Codable, Sendable {
    let titleID: String
    let name: String
    let version: String?
    let isHomebrew: Bool

    var id: String { titleID }
}

/// ShadowMount Plus HTTP/JSON API (POST + JSON): game list and icons.
nonisolated struct ShadowMountClient: Sendable {
    let baseURL: URL
    var session: URLSession = .shared

    func games() async throws -> [PlayStationGame] {
        struct Response: Decodable {
            let games: [Game]
            struct Game: Decodable {
                let titleID: String
                let titleName: String?
                let version: String?
                let path: String?
                enum CodingKeys: String, CodingKey { case titleID = "title_id", titleName = "title_name", version, path }
            }
        }
        var request = URLRequest(url: baseURL.appending(path: "api/v1/games"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"include_size":false}"#.utf8)
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ConsoleError.invalidResponse }
        return try JSONDecoder().decode(Response.self, from: data).games.map { game in
            PlayStationGame(titleID: game.titleID, name: game.titleName ?? game.titleID, version: game.version,
                    isHomebrew: game.path?.hasPrefix("/data/homebrew") ?? false)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func iconURL(for game: PlayStationGame) -> URL {
        baseURL.appending(path: "api/v1/games/icon")
            .appending(queryItems: [URLQueryItem(name: "title_id", value: game.titleID), URLQueryItem(name: "size", value: "cover")])
    }
}

nonisolated struct PS3Status: Sendable {
    let cpuTemperature: Int?
    let rsxTemperature: Int?
}

nonisolated enum ConsoleError: LocalizedError {
    case invalidResponse
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "Réponse invalide de la console."
        case .http(let code): "La console a répondu avec le code \(code)."
        }
    }
}

/// webMAN MOD web commands (https://github.com/aldostools/webMAN-MOD/wiki/Web-Commands).
/// webMAN has no API format: the game list is read from its HTML page.
nonisolated struct PlayStation3Client: Sendable {
    let baseURL: URL
    var session: URLSession = .shared

    /// Answers quickly when the console is on; times out when it's off.
    func status() async throws -> PS3Status {
        let text = String(decoding: try await get("/cpursx_ps3", timeout: 4), as: UTF8.self)
        func temperature(_ label: String) -> Int? {
            guard let match = text.firstMatch(of: try! Regex("\(label):\\s*(\\d+)")) else { return nil }
            return (match.output[1].substring).flatMap { Int($0) }
        }
        return PS3Status(cpuTemperature: temperature("CPU"), rsxTemperature: temperature("RSX"))
    }

    func games() async throws -> [PS3Game] {
        let html = String(decoding: try await get("/index.ps3", timeout: 30), as: UTF8.self)
        let pattern = /<div class="gc"><div class="ic"><a href="\/mount[._]ps3(?<path>[^"]+)"><img[^>]*?src="(?<cover>[^"]*)"[^>]*><\/a><\/div><div class="gn"><a[^>]*>(?<title>[^<]*)<\/a>/
        return html.matches(of: pattern).map { match in
            let path = String(match.output.path)
            return PS3Game(
                path: path,
                title: Self.cleanTitle(Self.decodeEntities(String(match.output.title))),
                coverPath: String(match.output.cover),
                platform: Self.platform(of: path)
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// "4.88 CEX Cobra 8.3" from the system information page.
    func firmware() async throws -> String? {
        let text = String(decoding: try await get("/cpursx.ps3?/sman.ps3", timeout: 10), as: UTF8.self)
            .replacing(/<[^>]*>/, with: " ")
        return text.firstMatch(of: /Firmware:\s*([^<\n]+?)\s+(?:PSID|IDPS|$)/).map { String($0.output.1) }
    }

    /// Version shown in webMAN's own pages ("webMAN MOD 1.47.48").
    func webMANVersion() async throws -> String? {
        let html = String(decoding: try await get("/cpursx.ps3", timeout: 10), as: UTF8.self)
        return html.firstMatch(of: /MAN MOD (\d+(?:\.\d+)+)/).map { String($0.output.1) }
    }

    /// APP_VER of an installed application, from its PARAM.SFO; nil when it isn't installed.
    func installedVersion(titleID: String) async throws -> String? {
        let data: Data
        do {
            data = try await get("/dev_hdd0/game/\(titleID)/PARAM.SFO", timeout: 10)
        } catch ConsoleError.http(404) {
            return nil
        }
        return Self.sfoValue("APP_VER", in: data)
    }

    /// Downloads a .pkg from a LAN address and installs it; restarts the console afterwards if asked.
    func installPackage(from url: URL, restart: Bool) async throws {
        _ = try await get("/xmb.ps3/install.ps3?url=\(url.absoluteString)" + (restart ? "?restart.ps3" : ""), timeout: 120)
    }

    /// Reads a string value from a PARAM.SFO (PSF) file.
    static func sfoValue(_ key: String, in data: Data) -> String? {
        let bytes = [UInt8](data)
        guard bytes.count > 20, bytes[0...3] == [0x00, 0x50, 0x53, 0x46] else { return nil }
        func u32(_ offset: Int) -> Int { Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24 }
        func u16(_ offset: Int) -> Int { Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 }
        let keyTable = u32(8), dataTable = u32(12), count = u32(16)
        for index in 0..<count {
            let entry = 20 + index * 16
            guard entry + 16 <= bytes.count else { break }
            let keyStart = keyTable + u16(entry)
            guard let keyEnd = bytes[keyStart...].firstIndex(of: 0) else { continue }
            guard String(decoding: bytes[keyStart..<keyEnd], as: UTF8.self) == key else { continue }
            let length = u32(entry + 4), start = dataTable + u32(entry + 12)
            guard start + length <= bytes.count else { return nil }
            return String(decoding: bytes[start..<start + length].prefix { $0 != 0 }, as: UTF8.self)
        }
        return nil
    }

    /// Mounts the game and starts it.
    func play(_ game: PS3Game) async throws {
        _ = try await get("/play.ps3" + game.path, timeout: 30)
    }

    /// Quits the running game back to the XMB.
    func exitGame() async throws {
        _ = try await get("/xmb.ps3$exit", timeout: 10)
    }

    /// Standby through the system menu's method (`?vsh`), like "Turn Off System" in the XMB:
    /// unlike a hard power-off, it keeps the console wakeable when Remote Start is on.
    func shutdown() async throws {
        _ = try await get("/shutdown.ps3?vsh", timeout: 10)
    }

    func coverURL(for game: PS3Game) -> URL? {
        URL(string: baseURL.absoluteString + game.coverPath.replacing(" ", with: "%20"))
    }

    private func get(_ pathAndQuery: String, timeout: TimeInterval) async throws -> Data {
        // webMAN paths contain "+", "[" or "$": appended as-is, URL(string:) encodes what must be.
        guard let url = URL(string: baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + pathAndQuery) else {
            throw ConsoleError.invalidResponse
        }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: timeout))
        guard let http = response as? HTTPURLResponse else { throw ConsoleError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw ConsoleError.http(http.statusCode) }
        return data
    }

    private static func platform(of path: String) -> PS3Game.Platform {
        if path.contains("/PS2ISO/") { return .ps2 }
        if path.contains("/PSXISO/") || path.contains("/PSXGAMES/") { return .ps1 }
        if path.contains("/PSPISO/") { return .psp }
        if path.contains("/GAMES/") || path.contains("/PS3ISO/") || path.contains("/GAMEZ/") { return .ps3 }
        return .other
    }

    /// "[PS1] [F] Oddworld - Abe's Exoddus [Disc1of2] [SLES-01502]" → "Oddworld - Abe's Exoddus (disque 1/2)".
    /// Removes leading tags and product codes (SLES-01502, BCES-01097 EU…), keeps the disc number.
    static func cleanTitle(_ title: String) -> String {
        var text = title
        var disc: String?
        if let match = text.firstMatch(of: /\[Disc ?(\d+) ?of ?(\d+)\]/.ignoresCase()) {
            disc = "disque \(match.output.1)/\(match.output.2)"
            text.removeSubrange(match.range)
        }
        // Leading tags: [PS1] [F] …
        while let match = text.prefixMatch(of: /\s*\[[^\]]{1,6}\]\s*/) {
            text.removeSubrange(match.range)
        }
        // Product codes in brackets or parentheses: [SLES-01502], (BCES-01097 EU), [BLES00168]
        text = text.replacing(/\s*[\[(][A-Z]{4}-?\d{5}[^\])]*[\])]/, with: "")
        text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { text = title }
        return disc.map { "\(text) (\($0))" } ?? text
    }

    private static func decodeEntities(_ text: String) -> String {
        [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")]
            .reduce(text) { $0.replacing($1.0, with: $1.1) }
            .trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Store

/// Remembers the game lists so the libraries show up with the consoles off.
nonisolated enum GameCatalog {
    static func load<Game: Decodable>(_ key: String) -> [Game] {
        guard let data = UserDefaults.standard.data(forKey: "consoles.catalog.\(key)") else { return [] }
        return (try? JSONDecoder().decode([Game].self, from: data)) ?? []
    }

    static func save<Game: Encodable>(_ games: [Game], _ key: String) {
        guard let data = try? JSONEncoder().encode(games) else { return }
        UserDefaults.standard.set(data, forKey: "consoles.catalog.\(key)")
    }
}

@Observable
final class ConsolesStore {
    enum PS3State {
        case unknown, offline
        case online(PS3Status)
    }

    private(set) var ps3State = PS3State.unknown
    private(set) var ps3Games: [PS3Game] = []
    private(set) var isBusy = false
    /// Firmware reported by webMAN, e.g. "4.88 CEX Cobra 8.3".
    private(set) var firmware: String?
    private(set) var updates: [PS3UpdateStatus] = []
    private(set) var isCheckingUpdates = false
    private(set) var installingHomebrew: String?
    private(set) var isWakingPS3 = false
    /// PS5 and PS4 states from Remote Play discovery (through the server).
    private(set) var ps5Status: AppleTVBridge.PlayStationStatus?
    private(set) var ps4Status: AppleTVBridge.PlayStationStatus?
    /// Games listed by ShadowMount Plus (needs the console on, with the payload running).
    private(set) var ps5Games: [PlayStationGame] = []
    /// Games installed on the PS4, read over FTP by the bridge.
    private(set) var ps4Games: [PlayStationGame] = []
    var errorMessage: String?
    /// Short confirmation after an action ("« Army of Two » lancé").
    var message: String?

    init() {
        ps3Games = GameCatalog.load("ps3")
        ps5Games = GameCatalog.load("ps5")
        ps4Games = GameCatalog.load("ps4")
    }

    var isPS3Configured: Bool { makePS3Client() != nil }

    var isPS3Online: Bool {
        if case .online = ps3State { return true }
        return false
    }

    var isPS5Configured: Bool { Self.host(SettingsKey.ps5Host) != nil }
    var isPS4Configured: Bool { Self.host(SettingsKey.ps4Host) != nil }

    nonisolated private static func host(_ key: String) -> String? {
        let host = UserDefaults.standard.string(forKey: key)?.trimmingCharacters(in: .whitespaces) ?? ""
        return host.isEmpty ? nil : host
    }

    /// MAC address used to wake the PS3 (needs Wake On LAN in the DEX debug settings).
    var ps3MAC: String? {
        let mac = UserDefaults.standard.string(forKey: SettingsKey.ps3MAC)?.trimmingCharacters(in: .whitespaces) ?? ""
        return mac.isEmpty ? nil : mac
    }

    func refresh() async {
        await refreshPS5()
        guard let client = makePS3Client() else {
            ps3State = .unknown
            return
        }
        do {
            ps3State = .online(try await client.status())
            ps3Games = try await client.games()
            GameCatalog.save(ps3Games, "ps3")
            errorMessage = nil
        } catch {
            if error.isCancellation { return }
            ps3State = .offline
        }
    }

    private func refreshPS5() async {
        guard let bridge = AppleTVBridge.fromSettings() else {
            ps5Status = nil
            ps4Status = nil
            return
        }
        if let host = Self.host(SettingsKey.ps5Host), let status = try? await bridge.playStationStatus(host: host) {
            ps5Status = status
            if status.state == "on", let client = makeShadowMountClient(), let games = try? await client.games() {
                ps5Games = games
                GameCatalog.save(games, "ps5")
            }
        }
        if let host = Self.host(SettingsKey.ps4Host), let status = try? await bridge.playStationStatus(host: host, isPS4: true) {
            ps4Status = status
            if status.state == "on", let games = try? await bridge.ps4Games(host: host) {
                ps4Games = games
                GameCatalog.save(games, "ps4")
            }
        }
    }

    /// Sends Wake-on-LAN through the server, then waits for webMAN to answer (about 15 s).
    func wakePS3() async {
        guard let mac = ps3MAC else { return }
        guard let bridge = AppleTVBridge.fromSettings() else {
            errorMessage = "Le relais du serveur est nécessaire : configure-le dans Réglages > Connexions."
            return
        }
        isWakingPS3 = true
        defer { isWakingPS3 = false }
        do {
            try await bridge.wake(mac: mac)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        for _ in 0..<20 {
            try? await Task.sleep(for: .seconds(3))
            await refresh()
            if isPS3Online {
                message = "PS3 allumée"
                return
            }
        }
        errorMessage = "La PS3 ne s'est pas allumée. Est-elle en veille (voyant rouge), avec le Wake On LAN activé ?"
    }

    func reloadGames() async {
        guard let client = makePS3Client() else { return }
        do {
            ps3Games = try await client.games()
            GameCatalog.save(ps3Games, "ps3")
        } catch {
            if !error.isCancellation { errorMessage = error.localizedDescription }
        }
    }

    /// Installed versions read on the PS3, latest versions read on GitHub.
    func checkUpdates() async {
        guard let client = makePS3Client(), isPS3Online else { return }
        isCheckingUpdates = true
        defer { isCheckingUpdates = false }
        firmware = try? await client.firmware()
        var result: [PS3UpdateStatus] = []
        for homebrew in PS3Homebrew.tracked {
            let installed: String? = if let titleID = homebrew.titleID {
                try? await client.installedVersion(titleID: titleID)
            } else {
                try? await client.webMANVersion()
            }
            let release = try? await Self.latestRelease(of: homebrew)
            result.append(PS3UpdateStatus(homebrew: homebrew, installed: installed, latest: release?.version, packageURL: release?.package))
        }
        updates = result
    }

    /// Server downloads the package, then webMAN fetches it on the LAN and installs it.
    func install(_ update: PS3UpdateStatus) async {
        guard let client = makePS3Client(), let package = update.packageURL else { return }
        guard let bridge = AppleTVBridge.fromSettings() else {
            errorMessage = "Le relais du serveur est nécessaire : configure-le dans Réglages > Connexions."
            return
        }
        installingHomebrew = update.homebrew.name
        defer { installingHomebrew = nil }
        do {
            let local = try await bridge.stagePS3Package(package)
            try await client.installPackage(from: local, restart: update.homebrew.needsRestart)
            message = update.homebrew.needsRestart
                ? "\(update.homebrew.name) \(update.latest ?? "") installé : la PS3 redémarre."
                : "\(update.homebrew.name) \(update.latest ?? "") installé."
            errorMessage = nil
        } catch {
            errorMessage = "Installation de \(update.homebrew.name) : \(error.localizedDescription)"
            return
        }
        if update.homebrew.needsRestart {
            ps3State = .unknown
            try? await Task.sleep(for: .seconds(45))
            await refresh()
        }
        await checkUpdates()
    }

    nonisolated private static func latestRelease(of homebrew: PS3Homebrew) async throws -> (version: String, package: URL?) {
        struct Release: Decodable {
            let tagName: String
            let assets: [Asset]
            struct Asset: Decodable {
                let name: String
                let browserDownloadURL: URL
                enum CodingKeys: String, CodingKey { case name, browserDownloadURL = "browser_download_url" }
            }
            enum CodingKeys: String, CodingKey { case tagName = "tag_name", assets }
        }
        let url = URL(string: "https://api.github.com/repos/\(homebrew.repository)/releases/latest")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.data(for: request)
        let release = try JSONDecoder().decode(Release.self, from: data)
        let pattern = try Regex(homebrew.assetPattern)
        let asset = release.assets.first { $0.name.wholeMatch(of: pattern) != nil }
        return (release.tagName, asset?.browserDownloadURL)
    }

    func play(_ game: PS3Game) async {
        await perform("« \(game.title) » lancé") { try await $0.play(game) }
    }

    func exitGame() async {
        await perform("Retour au menu de la PS3") { try await $0.exitGame() }
    }

    func shutdownPS3() async {
        await perform("PS3 en cours d'extinction") { try await $0.shutdown() }
        try? await Task.sleep(for: .seconds(5))
        await refresh()
    }

    func coverURL(for game: PS3Game) -> URL? {
        makePS3Client()?.coverURL(for: game)
    }

    private func perform(_ success: String, _ action: (PlayStation3Client) async throws -> Void) async {
        guard let client = makePS3Client() else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await action(client)
            message = success
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func ps4IconURL(for game: PlayStationGame) -> URL? {
        guard let host = Self.host(SettingsKey.ps4Host), let bridge = AppleTVBridge.fromSettings() else { return nil }
        return bridge.ps4IconURL(host: host, titleID: game.titleID)
    }

    func reloadPS4Games() async {
        guard let host = Self.host(SettingsKey.ps4Host), let bridge = AppleTVBridge.fromSettings(),
              let games = try? await bridge.ps4Games(host: host) else { return }
        ps4Games = games
        GameCatalog.save(games, "ps4")
    }

    func ps5IconURL(for game: PlayStationGame) -> URL? {
        makeShadowMountClient()?.iconURL(for: game)
    }

    func reloadPS5Games() async {
        guard let client = makeShadowMountClient(), let games = try? await client.games() else { return }
        ps5Games = games
        GameCatalog.save(games, "ps5")
    }

    private func makeShadowMountClient() -> ShadowMountClient? {
        guard let host = Self.host(SettingsKey.ps5Host), let url = URL(string: "http://\(host):10101") else { return nil }
        let remote = RemoteAccess.shared
        return ShadowMountClient(baseURL: remote.baseURL(local: url, service: .ps5) ?? url, session: remote.session)
    }

    private func makePS3Client() -> PlayStation3Client? {
        guard let urlString = UserDefaults.standard.string(forKey: SettingsKey.ps3URL),
              let url = URL(string: urlString.trimmingCharacters(in: .whitespaces)),
              url.scheme != nil else { return nil }
        let remote = RemoteAccess.shared
        return PlayStation3Client(baseURL: remote.baseURL(local: url, service: .ps3) ?? url, session: remote.session)
    }
}
