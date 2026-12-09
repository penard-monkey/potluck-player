// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bret Hash. OrfisKit is MIT-licensed: see sdk-swift/LICENSE.

import Foundation

/// What one attempt at the ingest endpoint came back with. The three cases are the whole retry
/// policy: only ``retry`` is worth buffering, and only ``terminal`` is worth telling the user about.
enum OrfisPostOutcome: Sendable {
    case sent(id: String)
    case retry(after: TimeInterval?)
    case terminal(status: Int)

    /// The status-code half of the retry policy. Split out so there is one place to read it and
    /// one place to change it — the live path and its tests cannot drift into disagreeing.
    ///
    /// A 429 is retryable on purpose: being over the hourly quota is a reason to wait, not a
    /// reason to lose someone's bug report. Everything else in the 4xx range is the server saying
    /// this exact body is unacceptable, which will still be true in half an hour.
    static func classify(status: Int, retryAfter: String? = nil) -> OrfisPostOutcome {
        if (200..<300).contains(status) { return .sent(id: "") }
        if status == 429 { return .retry(after: retryAfter.flatMap(TimeInterval.init)) }
        if status == 408 || status == 425 || status >= 500 { return .retry(after: nil) }
        return .terminal(status: status)
    }
}

/// A submission that has been written down but not yet accepted by the server.
struct OrfisPendingSubmission: Codable, Sendable, Identifiable {
    let id: UUID
    /// Held per entry so a build that changes `apiURL` still flushes what the old one buffered.
    let endpoint: URL
    var submission: OrfisSubmission
    let createdAt: Date
    var attempts: Int
    var nextAttemptAt: Date
}

/// A durable send queue on disk.
///
/// The server's half of "a submission is never lost" begins when a row is written. Before that
/// there is a network — the very thing a bug report is most likely to be about. A submission that
/// cannot be delivered is written to Application Support and retried later: when the path comes
/// back, on a timer, and on the next launch, which may be days away.
///
/// Retrying is safe because the server collapses an identical message from the same product inside
/// a 24-hour window onto the row it already holds, returning that row's id. The dangerous case —
/// the request landed but the response did not — therefore resolves to the original submission
/// rather than a second copy of it.
///
/// Everything here is stored post-scrub: the message and the log lines are redacted before they
/// are handed over, so a credential never reaches the disk any more than it reaches the network.
actor OrfisOutbox {
    /// A phone in a pocket for a week should not come back to a hundred queued reports.
    static let maxEntries = 12
    static let maxBytes = 1_000_000

    /// Past this a report is stale enough that the person has moved on. Bounds retry traffic too.
    static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    static let baseDelay: TimeInterval = 20
    static let maxDelay: TimeInterval = 30 * 60

    /// A backstop against hammering a permanently broken endpoint.
    static let maxAttempts = 20

    private let fileURL: URL?
    private var entries: [OrfisPendingSubmission] = []
    private var loaded = false
    private var flushing = false

    /// Passing nil for `fileURL` asks for the default location; passing a URL is how tests get a
    /// queue that does not collide with the host app's.
    init(fileURL: URL? = OrfisOutbox.defaultFileURL()) {
        self.fileURL = fileURL
    }

    // MARK: - Queue

    var pendingCount: Int {
        load()
        prune()
        return entries.count
    }

    /// When the next entry becomes eligible, so a caller can sleep exactly that long.
    var nextAttemptDate: Date? {
        load()
        prune()
        return entries.map(\.nextAttemptAt).min()
    }

    /// Writes a submission down for later. Returns false when it could not be stored at all —
    /// the one case where the caller must not promise the user that it is safe.
    @discardableResult
    func enqueue(_ submission: OrfisSubmission, endpoint: URL, retryAfter: TimeInterval? = nil) -> Bool {
        load()
        prune()

        let entry = OrfisPendingSubmission(
            id: UUID(),
            endpoint: endpoint,
            submission: submission,
            createdAt: Date(),
            attempts: 1,
            nextAttemptAt: Date().addingTimeInterval(Self.backoff(attempts: 1, retryAfter: retryAfter))
        )
        entries.append(entry)

        while entries.count > Self.maxEntries || encodedSize() > Self.maxBytes {
            guard shed() else { break }
        }
        // Shedding works oldest-first, so this entry is the last to go — but if it did go, it was
        // not queued and saying otherwise would be a lie to the person who wrote it.
        guard entries.contains(where: { $0.id == entry.id }) else {
            persist()
            return false
        }
        persist()
        return true
    }

    /// Attempts every entry that is due, oldest first. `sender` performs one POST; the retry
    /// policy stays here so it is the same policy whoever is doing the sending.
    @discardableResult
    func flush(sender: @Sendable (URL, Data) async -> OrfisPostOutcome) async -> [String] {
        guard !flushing else { return [] }
        flushing = true
        defer { flushing = false }

        load()
        prune()

        var sentIDs: [String] = []
        let due = entries.filter { $0.nextAttemptAt <= Date() }.map(\.id)

        for id in due {
            guard let entry = entries.first(where: { $0.id == id }) else { continue }
            // The server stamps its own arrival time, so a report written last night and flushed
            // this morning would be filed as this morning's. Telling it how long the wait was is
            // what keeps the cluster timeline and the growth trend honest.
            var replay = entry.submission
            replay.bufferedMs = Self.bufferedFor(entry.createdAt)
            guard let body = try? JSONEncoder().encode(replay) else {
                // Unencodable is not a network problem, and no amount of waiting fixes it.
                remove(id)
                continue
            }

            let outcome = await sender(entry.endpoint, body)
            // Re-found after the suspension: the queue is shared and may have moved under us.
            guard let index = entries.firstIndex(where: { $0.id == id }) else { continue }

            switch outcome {
            case let .sent(sentID):
                entries.remove(at: index)
                sentIDs.append(sentID)
            case .terminal:
                // A 400 will still be a 400 in half an hour. Holding it would only mean retrying
                // a rejection until it expired.
                entries.remove(at: index)
            case let .retry(after):
                entries[index].attempts += 1
                entries[index].nextAttemptAt = Date()
                    .addingTimeInterval(Self.backoff(attempts: entries[index].attempts, retryAfter: after))
            }
        }

        prune()
        persist()
        return sentIDs
    }

    func removeAll() {
        load()
        entries.removeAll()
        persist()
    }

    /// Test seam: brings every entry forward so a test does not have to wait out a real backoff.
    func makeAllDueForTesting() {
        load()
        for index in entries.indices {
            entries[index].nextAttemptAt = Date().addingTimeInterval(-1)
        }
        persist()
    }

    // MARK: - Policy

    /// Exponential with jitter, floored by any `Retry-After` the server sent. The jitter matters
    /// because an outage ends for every buffered client at the same instant.
    static func backoff(attempts: Int, retryAfter: TimeInterval?) -> TimeInterval {
        let exponential = min(baseDelay * pow(2, Double(max(attempts, 1) - 1)), maxDelay)
        let jittered = exponential * Double.random(in: 0.8...1.2)
        return max(jittered, retryAfter ?? 0)
    }

    /// How long an entry has waited, in milliseconds, clamped to what the server will accept.
    ///
    /// A duration rather than a timestamp because a device clock that is simply set wrong still
    /// measures an interval correctly — the offset cancels. A clock that *jumps* between queueing
    /// and sending does not, which is what the clamp is for: a negative wait becomes none, and one
    /// longer than the queue's own lifetime is nonsense the schema would reject anyway.
    static func bufferedFor(_ createdAt: Date, now: Date = Date()) -> Int {
        let elapsed = now.timeIntervalSince(createdAt) * 1000
        return Int(min(max(elapsed.rounded(), 0), lifetime * 1000))
    }

    private func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    /// Drops what has aged out or run out of attempts.
    private func prune() {
        let cutoff = Date().addingTimeInterval(-Self.lifetime)
        entries.removeAll { $0.createdAt < cutoff || $0.attempts >= Self.maxAttempts }
    }

    /// Frees space by one step, or reports that there is nothing left to give. Diagnostics go
    /// before submissions do: log lines are evidence and the message is the report, and losing the
    /// evidence still leaves something an admin can read.
    private func shed() -> Bool {
        if let index = entries.firstIndex(where: { !($0.submission.diagnostics?.isEmpty ?? true) }) {
            entries[index].submission.diagnostics = nil
            return true
        }
        guard !entries.isEmpty else { return false }
        let oldest = entries.min { $0.createdAt < $1.createdAt }
        guard let oldest else { return false }
        remove(oldest.id)
        return true
    }

    private func encodedSize() -> Int {
        (try? JSONEncoder().encode(entries).count) ?? 0
    }

    // MARK: - Storage

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        entries = (try? JSONDecoder().decode([OrfisPendingSubmission].self, from: data)) ?? []
    }

    /// Best effort by design. A device with no writable storage still gets in-memory retries for
    /// as long as the process lives, which is better than refusing the submission outright.
    private func persist() {
        guard let fileURL else { return }
        guard !entries.isEmpty else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        #if os(macOS)
        try? data.write(to: fileURL, options: .atomic)
        #else
        // Readable after the first unlock, so a report buffered before a reboot still flushes
        // from the background without waiting for the user to look at the screen.
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #endif
    }

    static func defaultFileURL() -> URL? {
        let manager = FileManager.default
        guard
            let base = try? manager.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        else { return nil }
        // Namespaced by bundle id: on an unsandboxed Mac, Application Support is shared ground.
        let directory = base
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "OrfisKit", isDirectory: true)
            .appendingPathComponent("Orfis", isDirectory: true)
        guard (try? manager.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        return directory.appendingPathComponent("outbox-v1.json")
    }
}
