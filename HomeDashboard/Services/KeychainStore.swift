import Foundation
import Security

/// Minimal wrapper around the Keychain to store secrets such as API keys.
nonisolated enum KeychainStore {
    private static let service = "HomeDashboard"

    static func string(for account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String?, for account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        guard let value, !value.isEmpty else { return }
        var attributes = query
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attributes as CFDictionary, nil)
    }
}

/// Keys shared between `@AppStorage` and the stores.
nonisolated enum SettingsKey {
    static let portainerURL = "portainer.url"
    /// Prefixes the per-container web interface address, completed with the container's name.
    static let dockerWebURLPrefix = "docker.webURL."
    static let portainerAllowSelfSigned = "portainer.allowSelfSigned"
    static let portainerAPIKey = "portainer.apiKey"
    static let jellyfinURL = "jellyfin.url"
    static let jellyfinAPIKey = "jellyfin.apiKey"
    static let jellyfinUserID = "jellyfin.userID"
    static let appleTVBridgeURL = "appletv.bridgeURL"
    static let appleTVBridgeToken = "appletv.bridgeToken"
    static let appleTVShowRemoteAfterPlay = "appletv.showRemoteAfterPlay"
    static let nasShareURL = "nas.shareURL"
    static let homeHiddenScenes = "home.hiddenScenes"
    static let consolesHiddenGames = "consoles.hiddenGames"
    static let consolesCollapsed = "consoles.collapsed"
    static let consolesOrder = "consoles.order"
    static let consolesHidesPS3Updates = "consoles.hidesPS3Updates"
    static let homeShowsPlan = "home.showsPlan"
    static let homeAssistantURL = "homeassistant.url"
    static let homeAssistantToken = "homeassistant.token"
    static let remoteDomain = "remote.domain"
    static let ps3URL = "consoles.ps3URL"
    static let ps3MAC = "consoles.ps3MAC"
    static let ps5Host = "consoles.ps5Host"
    static let ps4Host = "consoles.ps4Host"
    static let remotePreference = "remote.preference"
    static let remoteVideoKey = "remote.videoKey"
    static let remoteCertificate = "remote.certificate"
    static let remoteCertificatePassword = "remote.certificatePassword"
}
