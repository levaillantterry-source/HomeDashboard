import CryptoKit
import Foundation

/// Keeps game covers on disk so the libraries still look like libraries with the consoles off.
///
/// The consoles serve their covers without cache headers, so `URLCache` drops them; this cache
/// stores the bytes itself, keyed by the game rather than by its address, which changes with the
/// console's host or token.
nonisolated struct CoverCache: Sendable {
    static let shared = CoverCache()

    private let directory: URL

    private init() {
        // Application Support, not Caches: the system may empty Caches, and these covers can only
        // be fetched again with the consoles on — exactly the moment this cache exists to avoid.
        directory = URL.applicationSupportDirectory.appending(path: "covers", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Rebuildable from the consoles: no need to carry them in backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var directory = directory
        try? directory.setResourceValues(values)
    }

    /// Cover for a game: the stored one right away, then the fresh one if the console answers.
    /// Yields at most twice, so the grid fills in instantly and sharpens once downloaded.
    func covers(key: String, url: URL?, session: URLSession) -> AsyncStream<Data> {
        AsyncStream { continuation in
            let task = Task {
                let stored = await read(key: key)
                if let stored { continuation.yield(stored) }
                if let url, let downloaded = await download(url, session: session), downloaded != stored {
                    continuation.yield(downloaded)
                    await write(downloaded, key: key)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    @concurrent
    private func read(key: String) async -> Data? {
        try? Data(contentsOf: file(for: key))
    }

    @concurrent
    private func write(_ data: Data, key: String) async {
        try? data.write(to: file(for: key), options: .atomic)
    }

    @concurrent
    private func download(_ url: URL, session: URLSession) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        return data
    }

    /// Hashed: game identifiers hold slashes and other characters a file name can't take.
    private func file(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: digest)
    }
}
