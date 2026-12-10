import Foundation
import Network
import Observation
import Security
import Synchronization

/// Services reachable from outside through Caddy, each on its own subdomain.
nonisolated enum RemoteService: String, Sendable {
    case homeAssistant = "ha"
    case jellyfin
    case portainer
    case bridge
    /// webMAN MOD on the PS3 (no authentication of its own: reachable only with the client certificate).
    case ps3
    /// ShadowMount Plus API on the PS5 (no authentication: client certificate only).
    case ps5
    /// Jellyfin video streams for Infuse (no client certificate, secret key in the URL).
    case video
}

/// Picks local or remote addresses: at home the app talks to 192.168.x.x directly;
/// elsewhere it goes through https://<service>.<domain>, presenting the client certificate.
@Observable
final class RemoteAccess {
    static let shared = RemoteAccess()

    enum Preference: String, CaseIterable, Identifiable {
        case automatic, alwaysLocal, alwaysRemote
        var id: String { rawValue }
    }

    /// Whether requests currently go through the remote addresses.
    private(set) var isRemote = false
    private(set) var lastCheck: Date?
    /// Subject and expiry of the imported client certificate, for display.
    private(set) var certificateSummary: String?

    var preference: Preference {
        get {
            access(keyPath: \.preference)
            return Preference(rawValue: UserDefaults.standard.string(forKey: SettingsKey.remotePreference) ?? "") ?? .automatic
        }
        set {
            withMutation(keyPath: \.preference) {
                UserDefaults.standard.set(newValue.rawValue, forKey: SettingsKey.remotePreference)
            }
            Task { await updateMode() }
        }
    }

    /// Domain without scheme, e.g. "pakko-maison.duckdns.org".
    var domain: String? {
        let value = UserDefaults.standard.string(forKey: SettingsKey.remoteDomain)?.trimmingCharacters(in: .whitespaces) ?? ""
        return value.isEmpty ? nil : value
    }

    var isConfigured: Bool { domain != nil && certificateSummary != nil }

    /// Shared session: answers client-certificate challenges from Caddy, default handling otherwise.
    let session: URLSession
    @ObservationIgnored private let certificateDelegate = ClientCertificateDelegate()
    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        let configuration = URLSessionConfiguration.default
        // Cache disque généreux : les jaquettes des consoles survivent aux redémarrages de l'app.
        configuration.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 256 << 20)
        session = URLSession(configuration: configuration, delegate: certificateDelegate, delegateQueue: nil)
        reloadCertificate()
        // Re-check whenever the network changes (Wi-Fi ↔ cellular, leaving home…).
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in await self?.updateMode() }
        }
        monitor.start(queue: DispatchQueue(label: "RemoteAccess.path"))
    }

    /// Base URL for a service: the local one at home, the remote subdomain elsewhere.
    func baseURL(local: URL?, service: RemoteService) -> URL? {
        guard isRemote, let domain else { return local }
        return URL(string: "https://\(service.rawValue).\(domain)")
    }

    /// Key that lets Infuse play Jellyfin streams through video.<domain>.
    var videoKey: String? { KeychainStore.string(for: SettingsKey.remoteVideoKey) }

    // MARK: - Mode

    func updateMode() async {
        let remote: Bool
        switch preference {
        case .alwaysLocal:
            remote = false
        case .alwaysRemote:
            remote = domain != nil
        case .automatic:
            if domain == nil {
                remote = false
            } else {
                remote = !(await Self.isLocalServerReachable())
            }
        }
        lastCheck = .now
        if remote != isRemote { isRemote = remote }
    }

    /// The home server answers quickly on the LAN; elsewhere 192.168.x.x doesn't respond.
    /// Any HTTP answer counts, even an error status.
    private static func isLocalServerReachable() async -> Bool {
        let keys = [SettingsKey.appleTVBridgeURL, SettingsKey.homeAssistantURL, SettingsKey.jellyfinURL]
        let candidates = keys.compactMap { UserDefaults.standard.string(forKey: $0) }.compactMap { URL(string: $0) }
        guard let url = candidates.first else { return true }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.data(from: url)
            return response is HTTPURLResponse
        } catch {
            return false
        }
    }

    // MARK: - Client certificate

    /// Imports a .p12 file (certificate + private key) protected by `password` and keeps it in the Keychain.
    func importCertificate(_ data: Data, password: String) throws {
        _ = try ClientCertificateDelegate.identity(from: data, password: password)
        KeychainStore.set(data.base64EncodedString(), for: SettingsKey.remoteCertificate)
        KeychainStore.set(password, for: SettingsKey.remoteCertificatePassword)
        reloadCertificate()
    }

    func removeCertificate() {
        KeychainStore.set(nil, for: SettingsKey.remoteCertificate)
        KeychainStore.set(nil, for: SettingsKey.remoteCertificatePassword)
        reloadCertificate()
    }

    private func reloadCertificate() {
        guard let base64 = KeychainStore.string(for: SettingsKey.remoteCertificate),
              let data = Data(base64Encoded: base64),
              let password = KeychainStore.string(for: SettingsKey.remoteCertificatePassword),
              let identity = try? ClientCertificateDelegate.identity(from: data, password: password) else {
            certificateDelegate.setIdentity(nil)
            certificateSummary = nil
            return
        }
        certificateDelegate.setIdentity(identity)
        certificateSummary = Self.summary(of: identity)
    }

    private static func summary(of identity: SecIdentity) -> String {
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        guard let certificate else { return "Certificat importé" }
        return (SecCertificateCopySubjectSummary(certificate) as String?) ?? "Certificat importé"
    }
}

nonisolated enum RemoteAccessError: LocalizedError {
    case wrongPassword
    case invalidFile

    var errorDescription: String? {
        switch self {
        case .wrongPassword: "Mot de passe du certificat incorrect."
        case .invalidFile: "Ce fichier ne contient pas de certificat client valide (.p12)."
        }
    }
}

/// Presents the imported identity when Caddy asks for a client certificate.
nonisolated final class ClientCertificateDelegate: NSObject, URLSessionDelegate, Sendable {
    private let identity = Mutex<SecIdentity?>(nil)

    func setIdentity(_ newIdentity: SecIdentity?) {
        identity.withLock { $0 = newIdentity }
    }

    static func identity(from data: Data, password: String) throws -> SecIdentity {
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items)
        if status == errSecAuthFailed { throw RemoteAccessError.wrongPassword }
        guard status == errSecSuccess,
              let entries = items as? [[String: Any]],
              let first = entries.first,
              let value = first[kSecImportItemIdentity as String] else { throw RemoteAccessError.invalidFile }
        // CoreFoundation type: the cast always succeeds once the key is present.
        return value as! SecIdentity
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate,
              let identity = identity.withLock({ $0 }) else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(identity: identity, certificates: nil, persistence: .forSession))
    }
}
