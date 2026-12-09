// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bret Hash. OrfisKit is MIT-licensed: see sdk-swift/LICENSE.

import Foundation
import Network

/// Minimum message length. Matches `MESSAGE_MIN` on the server, checked here so a too-short
/// message is a helpful inline hint rather than a round trip that ends in a 400.
public let orfisMessageMinimum = 10
public let orfisMessageMaximum = 5_000

struct OrfisSubmission: Codable, Sendable {
    let key: String
    let type: String
    let message: String
    let surface: String
    let appVersion: String?
    let contactEmail: String?
    let licenseRef: String?
    let userRef: String?
    let device: OrfisDeviceContext
    /// A `var` so a queue running out of room can drop the log lines and keep the report.
    var diagnostics: [OrfisDiagnosticStream]?
    let elapsedMs: Int?
    /// Set by the outbox on the way out, never at the call site. See `OrfisOutbox.bufferedFor`.
    var bufferedMs: Int?
}

struct OrfisSubmissionResponse: Decodable, Sendable {
    let id: String
    let status: String
}

/// How a submission ended up.
///
/// ``queued`` is not a failure: the submission is on disk and will be retried until it lands or
/// ages out, across launches. It is a separate case from ``sent`` only because the two make
/// different promises to the person who wrote the report, and the UI should say which one it means.
public enum OrfisSubmitOutcome: Sendable, Equatable {
    case sent(id: String)
    case queued
}

/// The client. Configure once at launch, then either present ``OrfisFeedbackView`` or call
/// ``submit(type:message:contactEmail:includeDiagnostics:elapsedMs:)`` from your own UI.
///
/// ```swift
/// Orfis.configure(.init(key: "pk_audiorb_…", apiURL: URL(string: "https://orfis.example")!))
/// ```
///
/// A submission that cannot reach the server is buffered on disk and retried — when the network
/// path comes back, on a timer, and on the next launch. Nothing the host app has to arrange.
public actor Orfis {
    public static let shared = Orfis()

    private var configuration: OrfisConfiguration?
    private let session: URLSession
    private let outbox: OrfisOutbox
    private let monitorsReachability: Bool
    private var reachability: OrfisReachability?
    private var retryTask: Task<Void, Never>?

    init(
        session: URLSession = .shared,
        outbox: OrfisOutbox = OrfisOutbox(),
        monitorsReachability: Bool = true
    ) {
        self.session = session
        self.outbox = outbox
        self.monitorsReachability = monitorsReachability
    }

    public static func configure(_ configuration: OrfisConfiguration) {
        Task { await shared.setConfiguration(configuration) }
    }

    func setConfiguration(_ configuration: OrfisConfiguration) {
        self.configuration = configuration
        startMonitoring()
        // Configuration is the earliest moment anything buffered by a previous launch can be sent.
        Task { await self.flushPending() }
    }

    public func currentConfiguration() -> OrfisConfiguration? {
        configuration
    }

    /// Submissions waiting on a retry. Survives launches, so this can be non-zero at startup.
    public var pendingCount: Int {
        get async { await outbox.pendingCount }
    }

    /// Gathers exactly what a submission would send, so a disclosure panel can show it before
    /// the user commits. Bug reports carry log lines; feedback carries device context only.
    public func previewDiagnostics(for type: OrfisFeedbackType) -> (device: OrfisDeviceContext, streams: [OrfisDiagnosticStream]) {
        let device = OrfisDeviceContext.current()
        guard let configuration, type == .bug else { return (device, []) }
        return (device, OrfisDiagnostics.collect(configuration: configuration))
    }

    @discardableResult
    public func submit(
        type: OrfisFeedbackType,
        message: String,
        contactEmail: String? = nil,
        includeDiagnostics: Bool = true,
        elapsedMs: Int? = nil
    ) async throws -> OrfisSubmitOutcome {
        guard let configuration else { throw OrfisError.notConfigured }

        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= orfisMessageMinimum else {
            throw OrfisError.messageTooShort(minimum: orfisMessageMinimum)
        }

        // Scrubbed before it leaves the device, and scrubbed again server-side. A credential
        // pasted into a feedback box should never reach the network — or, once there is a queue
        // behind this, the disk — in the first place.
        let body = OrfisSubmission(
            key: configuration.key,
            type: type.rawValue,
            message: Scrubber.scrubSecretsOnly(String(trimmed.prefix(orfisMessageMaximum))),
            surface: configuration.surface.rawValue,
            appVersion: OrfisAppVersion.current,
            contactEmail: contactEmail?.trimmingCharacters(in: .whitespaces).nilIfEmpty,
            licenseRef: configuration.licenseRef,
            userRef: configuration.userRef,
            device: OrfisDeviceContext.current(),
            diagnostics: (type == .bug && includeDiagnostics)
                ? OrfisDiagnostics.collect(configuration: configuration).nilIfEmpty
                : nil,
            elapsedMs: elapsedMs,
            bufferedMs: nil
        )

        let endpoint = configuration.apiURL.appendingPathComponent("v1/feedback")
        guard let data = try? JSONEncoder().encode(body) else {
            throw OrfisError.transport("the submission could not be encoded")
        }

        switch await Self.post(session: session, url: endpoint, body: data) {
        case let .sent(id):
            // A working network is the moment to drain anything an earlier one stranded.
            Task { await self.flushPending() }
            return .sent(id: id)
        case let .terminal(status):
            throw OrfisError.rejected(status: status)
        case let .retry(after):
            guard await outbox.enqueue(body, endpoint: endpoint, retryAfter: after) else {
                throw OrfisError.transport("the submission could not be sent or stored")
            }
            await scheduleRetry()
            return .queued
        }
    }

    /// Attempts every buffered submission that is due. Called automatically on configuration, when
    /// the network path comes back, and on a timer; call it yourself from a `scenePhase` change if
    /// you want a foregrounded app to try immediately rather than at the next scheduled attempt.
    public func flushPending() async {
        let session = self.session
        await outbox.flush { url, body in
            await Self.post(session: session, url: url, body: body)
        }
        await scheduleRetry()
    }

    // MARK: - Retry plumbing

    private func startMonitoring() {
        guard monitorsReachability, reachability == nil else { return }
        reachability = OrfisReachability { [weak self] in
            Task { await self?.flushPending() }
        }
    }

    private func scheduleRetry() async {
        retryTask?.cancel()
        retryTask = nil
        guard let next = await outbox.nextAttemptDate else { return }
        let delay = max(next.timeIntervalSinceNow, 1)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.flushPending()
        }
    }

    /// One attempt, classified. Retryable and terminal are separated here and nowhere else, so the
    /// live path and the queue can never disagree about what is worth trying again.
    nonisolated static func post(session: URLSession, url: URL, body: Data) async -> OrfisPostOutcome {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 20
        request.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            return .retry(after: nil)
        }

        guard let http = response as? HTTPURLResponse else { return .retry(after: nil) }

        let outcome = OrfisPostOutcome.classify(
            status: http.statusCode,
            retryAfter: http.value(forHTTPHeaderField: "Retry-After")
        )
        guard case .sent = outcome else { return outcome }
        return .sent(id: (try? JSONDecoder().decode(OrfisSubmissionResponse.self, from: data).id) ?? "")
    }
}

/// Tells the client when a usable network path appears, which is the cheapest possible trigger for
/// draining the queue: no polling, and no waiting out a backoff that a returning Wi-Fi has made
/// unnecessary.
final class OrfisReachability: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.orfis.reachability")

    init(onSatisfied: @escaping @Sendable () -> Void) {
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            onSatisfied()
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

extension Array {
    var nilIfEmpty: [Element]? { isEmpty ? nil : self }
}
