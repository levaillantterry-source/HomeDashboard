import Foundation
import Observation
import Synchronization

/// Result of a speed test. Kept for the session only: each launch starts blank.
struct SpeedTestResult {
    let pingMilliseconds: Double
    let downloadMbps: Double
    let uploadMbps: Double
    let date: Date
}

/// Internet speed test against Cloudflare's public speed test endpoints (the ones behind speed.cloudflare.com).
@Observable
final class SpeedTestStore {
    enum Phase: Equatable {
        case idle, ping, download, upload
    }

    private(set) var phase = Phase.idle
    private(set) var lastResult: SpeedTestResult?
    /// Values of the run in progress, filled phase by phase.
    private(set) var ping: Double?
    private(set) var download: Double?
    private(set) var upload: Double?
    /// Throughput over the last second, for the phase in progress.
    private(set) var liveMbps: Double?
    var errorMessage: String?

    var isRunning: Bool { phase != .idle }

    private static let baseURL = URL(string: "https://speed.cloudflare.com")!
    /// Cloudflare refuses downloads of 100 MB or more per request.
    private static let chunkSize = 25_000_000
    private static let lanes = 4
    private static let measureDuration = Duration.seconds(8)
    /// TCP needs a moment to ramp up; bytes received before this are not counted.
    private static let warmUp = Duration.milliseconds(1500)

    func run() async {
        guard !isRunning else { return }
        errorMessage = nil
        ping = nil
        download = nil
        upload = nil
        defer {
            phase = .idle
            liveMbps = nil
        }

        do {
            phase = .ping
            ping = try await measurePing()

            phase = .download
            download = try await measureThroughput { session in
                session.dataTask(with: Self.baseURL.appending(path: "__down").appending(queryItems: [
                    URLQueryItem(name: "bytes", value: String(Self.chunkSize))
                ]))
            }

            phase = .upload
            let payload = Data(count: Self.chunkSize)
            upload = try await measureThroughput { session in
                var request = URLRequest(url: Self.baseURL.appending(path: "__up"))
                request.httpMethod = "POST"
                return session.uploadTask(with: request, from: payload)
            }

            if let ping, let download, let upload {
                let result = SpeedTestResult(pingMilliseconds: ping, downloadMbps: download, uploadMbps: upload, date: .now)
                lastResult = result
            }
        } catch {
            if !error.isCancellation { errorMessage = Self.message(for: error) }
        }
    }

    // MARK: - Measurements

    /// Median round trip of tiny requests, after a first one that pays for DNS and TLS.
    /// Prefers the network RTT Cloudflare measures itself (`server-timing: cfL4;desc="…rtt=…"`);
    /// otherwise uses URLSession's request-sent → first-byte time minus the reported processing time.
    private func measurePing() async throws -> Double {
        let session = URLSession(configuration: Self.configuration)
        defer { session.finishTasksAndInvalidate() }
        let url = Self.baseURL.appending(path: "__down").appending(queryItems: [URLQueryItem(name: "bytes", value: "0")])
        var samples: [Double] = []
        for attempt in 0..<6 {
            let metrics = MetricsCollector()
            let (_, response) = try await session.data(from: url, delegate: metrics)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw SpeedTestError.server }
            guard attempt > 0,
                  let transaction = metrics.transaction,
                  let requestStart = transaction.requestStartDate,
                  let responseStart = transaction.responseStartDate else { continue }
            let serverTiming = http.value(forHTTPHeaderField: "Server-Timing") ?? ""
            if let rtt = Self.networkRTT(in: serverTiming) {
                samples.append(rtt)
            } else {
                let roundTrip = responseStart.timeIntervalSince(requestStart) * 1000
                samples.append(max(roundTrip - Self.processingTime(in: serverTiming), 0))
            }
        }
        guard !samples.isEmpty else { throw SpeedTestError.server }
        return samples.sorted()[samples.count / 2]
    }

    /// Network RTT in milliseconds from `cfL4;desc="?proto=TCP&rtt=15872&…"` (value in microseconds).
    private static func networkRTT(in serverTiming: String) -> Double? {
        guard let match = serverTiming.firstMatch(of: /[?&]rtt=(\d+)/), let microseconds = Double(match.1) else { return nil }
        return microseconds / 1000
    }

    /// Sum of every `dur=` entry (milliseconds), e.g. `cfSpeedEdge;dur=6, cfSpeedWorker;dur=40`.
    private static func processingTime(in serverTiming: String) -> Double {
        serverTiming.matches(of: /dur=([\d.]+)/).compactMap { Double($0.1) }.reduce(0, +)
    }

    /// Keeps several connections busy for a fixed time and returns the throughput in Mbit/s.
    private func measureThroughput(makeTask: @escaping @Sendable (URLSession) -> URLSessionTask) async throws -> Double {
        let meter = TransferMeter(makeTask: makeTask)
        // One session per lane: a single session would multiplex all requests over one
        // HTTP/2 connection and underestimate the line's capacity.
        let sessions = (0..<Self.lanes).map { _ in
            URLSession(configuration: Self.configuration, delegate: meter, delegateQueue: nil)
        }
        defer {
            meter.stop()
            sessions.forEach { $0.invalidateAndCancel() }
        }
        for session in sessions {
            makeTask(session).resume()
        }

        let clock = ContinuousClock()
        let start = clock.now
        var samples: [(time: ContinuousClock.Instant, bytes: Int64)] = []
        var warmUpSample: (time: ContinuousClock.Instant, bytes: Int64)?

        while clock.now - start < Self.measureDuration {
            try await Task.sleep(for: .milliseconds(250))
            if let failure = meter.failure { throw failure }

            let sample = (time: clock.now, bytes: meter.bytes)
            samples.append(sample)
            if warmUpSample == nil, sample.time - start >= Self.warmUp {
                warmUpSample = sample
            }
            // Live value: throughput over roughly the last second.
            if let reference = samples.first(where: { sample.time - $0.time <= .seconds(1) }), reference.time < sample.time {
                liveMbps = Self.mbps(bytes: sample.bytes - reference.bytes, over: sample.time - reference.time)
            }
        }

        guard let warmUpSample, let last = samples.last, last.time > warmUpSample.time else { throw SpeedTestError.server }
        return Self.mbps(bytes: last.bytes - warmUpSample.bytes, over: last.time - warmUpSample.time)
    }

    private static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // A test transfers hundreds of MB on a fast line: Wi-Fi only.
        configuration.allowsCellularAccess = false
        configuration.timeoutIntervalForRequest = 15
        return configuration
    }

    private static func mbps(bytes: Int64, over duration: Duration) -> Double {
        Double(bytes) * 8 / duration.seconds / 1_000_000
    }

    private static func message(for error: Error) -> String {
        if let urlError = error as? URLError, urlError.code == .notConnectedToInternet {
            return urlError.networkUnavailableReason == .cellular
                ? "Le test ne fonctionne qu'en Wi-Fi."
                : "Pas de connexion Internet."
        }
        return error.localizedDescription
    }
}

nonisolated enum SpeedTestError: LocalizedError {
    case server

    var errorDescription: String? { "Le serveur de test n'a pas répondu correctement." }
}

/// Counts bytes received or sent by a URLSession and restarts each finished request,
/// so every connection stays busy until `stop()`.
nonisolated final class TransferMeter: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var bytes: Int64 = 0
        var isRunning = true
        var failure: Error?
    }

    private let state = Mutex(State())
    private let makeTask: @Sendable (URLSession) -> URLSessionTask

    init(makeTask: @escaping @Sendable (URLSession) -> URLSessionTask) {
        self.makeTask = makeTask
    }

    var bytes: Int64 { state.withLock { $0.bytes } }
    var failure: Error? { state.withLock { $0.failure } }

    func stop() {
        state.withLock { $0.isRunning = false }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        state.withLock { if $0.isRunning { $0.bytes += Int64(data.count) } }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        state.withLock { if $0.isRunning { $0.bytes += bytesSent } }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode
        let shouldRestart = state.withLock { state -> Bool in
            guard state.isRunning else { return false }
            if let error {
                state.failure = error
            } else if statusCode != 200 {
                state.failure = SpeedTestError.server
            }
            if state.failure != nil { state.isRunning = false }
            return state.isRunning
        }
        if shouldRestart {
            makeTask(session).resume()
        }
    }
}

/// Captures the timing metrics of a single request.
nonisolated final class MetricsCollector: NSObject, URLSessionTaskDelegate, Sendable {
    private let metrics = Mutex<URLSessionTaskTransactionMetrics?>(nil)

    var transaction: URLSessionTaskTransactionMetrics? { metrics.withLock { $0 } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        self.metrics.withLock { $0 = metrics.transactionMetrics.last }
    }
}

private extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
