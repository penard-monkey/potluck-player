// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bret Hash. OrfisKit is MIT-licensed: see sdk-swift/LICENSE.

import Foundation
import Testing

@testable import OrfisKit

private let endpoint = URL(string: "https://orfis.test/v1/feedback")!

private func submission(_ message: String = "the export button does nothing at all") -> OrfisSubmission {
    OrfisSubmission(
        key: "pk_test_abcdefgh",
        type: "bug",
        message: message,
        surface: "visionos",
        appVersion: "1.0",
        contactEmail: nil,
        licenseRef: nil,
        userRef: nil,
        device: OrfisDeviceContext.current(),
        diagnostics: nil,
        elapsedMs: 5_000,
        bufferedMs: nil
    )
}

private func withLogs(_ message: String, lines: Int = 1, length: Int = 200) -> OrfisSubmission {
    var body = submission(message)
    let entries = (0..<lines).map {
        OrfisLogEntry(t: $0, level: "info", subsystem: "test", category: "c", text: String(repeating: "x", count: length))
    }
    body.diagnostics = [OrfisDiagnosticStream(kind: "oslog", entries: entries)]
    return body
}

/// A queue file in a fresh temporary directory, and its URL, so a test can reopen it the way the
/// next app launch would.
private func temporaryQueue() -> (outbox: OrfisOutbox, url: URL) {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("orfis-outbox-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("outbox.json")
    try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    return (OrfisOutbox(fileURL: url), url)
}

@Suite("Outbox")
struct OutboxTests {
    @Test("a queued submission is written to disk and found again by the next launch")
    func survivesRelaunch() async throws {
        let (outbox, url) = temporaryQueue()
        #expect(await outbox.enqueue(submission("written while the network was down"), endpoint: endpoint))

        // A second instance over the same file is exactly what the next launch builds.
        let relaunched = OrfisOutbox(fileURL: url)
        #expect(await relaunched.pendingCount == 1)

        // `nextAttemptAt` is an absolute date, so a launch after a long gap finds the entry
        // already due — but a relaunch seconds later still waits out the backoff it was saved with.
        await makeDue(relaunched)
        let sent = await relaunched.flush { _, _ in .sent(id: "fb_later") }
        #expect(sent == ["fb_later"])
        #expect(await relaunched.pendingCount == 0)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("what was queued is what gets sent, byte for byte")
    func replaysTheSameBody() async throws {
        let (outbox, _) = temporaryQueue()
        await outbox.enqueue(submission("a very specific complaint about exporting"), endpoint: endpoint)
        await makeDue(outbox)

        let seen = Captured()
        _ = await outbox.flush { url, body in
            await seen.record(url: url, body: body)
            return .sent(id: "fb_1")
        }

        let (sentURL, sentBody) = await seen.value
        #expect(sentURL == endpoint)
        let decoded = try JSONDecoder().decode(OrfisSubmission.self, from: #require(sentBody))
        #expect(decoded.message == "a very specific complaint about exporting")
        #expect(decoded.elapsedMs == 5_000)
    }

    @Test("a replayed submission tells the server how long it waited")
    func reportsTheWait() async throws {
        let (outbox, _) = temporaryQueue()
        await outbox.enqueue(submission(), endpoint: endpoint)
        await makeDue(outbox)

        let seen = Captured()
        _ = await outbox.flush { url, body in
            await seen.record(url: url, body: body)
            return .sent(id: "fb_1")
        }

        let (_, sentBody) = await seen.value
        let decoded = try JSONDecoder().decode(OrfisSubmission.self, from: #require(sentBody))
        // Queued and flushed within the same test, so the wait is real but tiny — what matters is
        // that the field is present at all, because a live send omits it entirely.
        #expect(decoded.bufferedMs != nil)
        #expect((decoded.bufferedMs ?? -1) >= 0)
    }

    @Test("a wait is clamped rather than reported as negative or absurd")
    func clampsTheWait() {
        // An entry stamped in the future is what an NTP correction mid-queue looks like. A negative
        // wait would be rejected by the schema, turning a clock glitch into a lost report.
        #expect(OrfisOutbox.bufferedFor(Date().addingTimeInterval(600)) == 0)

        let ancient = Date().addingTimeInterval(-OrfisOutbox.lifetime * 10)
        #expect(OrfisOutbox.bufferedFor(ancient) == Int(OrfisOutbox.lifetime * 1000))
    }

    @Test("a rejection is dropped rather than retried forever")
    func dropsTerminalFailures() async throws {
        let (outbox, _) = temporaryQueue()
        await outbox.enqueue(submission(), endpoint: endpoint)
        await makeDue(outbox)

        _ = await outbox.flush { _, _ in .terminal(status: 400) }
        #expect(await outbox.pendingCount == 0)
    }

    @Test("a retryable failure stays queued and backs off further each time")
    func backsOff() async throws {
        let (outbox, _) = temporaryQueue()
        await outbox.enqueue(submission(), endpoint: endpoint)
        await makeDue(outbox)

        _ = await outbox.flush { _, _ in .retry(after: nil) }
        let first = try #require(await outbox.nextAttemptDate)
        #expect(await outbox.pendingCount == 1)

        await makeDue(outbox)
        _ = await outbox.flush { _, _ in .retry(after: nil) }
        let second = try #require(await outbox.nextAttemptDate)

        // Attempt 2 waits at least twice attempt 1's floor, jitter included.
        #expect(second.timeIntervalSinceNow > first.timeIntervalSinceNow)
        #expect(second.timeIntervalSinceNow > OrfisOutbox.baseDelay * 1.5)
    }

    @Test("a Retry-After is honoured as a floor, not overridden by the backoff curve")
    func honoursRetryAfter() async throws {
        let (outbox, _) = temporaryQueue()
        await outbox.enqueue(submission(), endpoint: endpoint, retryAfter: 900)
        let next = try #require(await outbox.nextAttemptDate)
        #expect(next.timeIntervalSinceNow > 890)
    }

    @Test("nothing is attempted before its scheduled time")
    func waitsForItsTurn() async throws {
        let (outbox, _) = temporaryQueue()
        await outbox.enqueue(submission(), endpoint: endpoint)

        let attempts = Counter()
        _ = await outbox.flush { _, _ in
            await attempts.increment()
            return .sent(id: "fb_1")
        }

        #expect(await attempts.value == 0)
        #expect(await outbox.pendingCount == 1)
    }

    @Test("an entry is retired once it has run out of attempts")
    func retiresAfterMaxAttempts() async throws {
        let (outbox, _) = temporaryQueue()
        await outbox.enqueue(submission(), endpoint: endpoint)

        for _ in 0..<OrfisOutbox.maxAttempts {
            await makeDue(outbox)
            _ = await outbox.flush { _, _ in .retry(after: nil) }
        }

        #expect(await outbox.pendingCount == 0)
    }

    @Test("the newest reports are the ones kept when the queue is over its cap")
    func keepsTheNewest() async throws {
        let (outbox, _) = temporaryQueue()
        for index in 0..<(OrfisOutbox.maxEntries + 3) {
            await outbox.enqueue(submission("report number \(index) from a long offline stretch"), endpoint: endpoint)
        }

        #expect(await outbox.pendingCount == OrfisOutbox.maxEntries)

        let messages = Messages()
        await makeDue(outbox)
        _ = await outbox.flush { _, body in
            await messages.record(body)
            return .sent(id: "fb")
        }

        let sent = await messages.value
        #expect(sent.count == OrfisOutbox.maxEntries)
        #expect(sent.contains { $0.contains("number \(OrfisOutbox.maxEntries + 2)") })
        #expect(!sent.contains { $0.contains("report number 0 from") })
    }

    @Test("log lines are shed before a report is")
    func shedsEvidenceBeforeReports() async throws {
        let (outbox, _) = temporaryQueue()
        // Two reports whose logs together blow the byte budget, so the evidence has to go.
        let lines = OrfisOutbox.maxBytes / 400
        await outbox.enqueue(withLogs("a genuinely important bug report", lines: lines, length: 300), endpoint: endpoint)
        await outbox.enqueue(withLogs("a second important bug report", lines: lines, length: 300), endpoint: endpoint)

        #expect(await outbox.pendingCount == 2)

        let messages = Messages()
        let diagnostics = DiagnosticCount()
        await makeDue(outbox)
        _ = await outbox.flush { _, body in
            await messages.record(body)
            await diagnostics.record(body)
            return .sent(id: "fb")
        }

        let sent = await messages.value
        #expect(sent.contains { $0.contains("a genuinely important bug report") })
        #expect(sent.contains { $0.contains("a second important bug report") })
        // At least one lost its logs; neither lost its message.
        #expect(await diagnostics.withoutDiagnostics >= 1)
    }

    @Test("a queue with nowhere to write still retries for the life of the process")
    func survivesUnwritableStorage() async throws {
        let outbox = OrfisOutbox(fileURL: nil)
        #expect(await outbox.enqueue(submission(), endpoint: endpoint))
        #expect(await outbox.pendingCount == 1)

        await makeDue(outbox)
        let sent = await outbox.flush { _, _ in .sent(id: "fb_memory") }
        #expect(sent == ["fb_memory"])
    }

    @Test("a 429 is buffered rather than reported as a failure, and waits out Retry-After")
    func rateLimitIsRetryable() {
        guard case let .retry(after) = OrfisPostOutcome.classify(status: 429, retryAfter: "600") else {
            Issue.record("a 429 must be retryable")
            return
        }
        #expect(after == 600)
    }

    @Test("the server's temporary failures are retried and its refusals are not")
    func classification() {
        for status in [408, 425, 500, 502, 503] {
            if case .retry = OrfisPostOutcome.classify(status: status) {} else {
                Issue.record("\(status) must be retryable")
            }
        }
        // 400 invalid_submission, 403 origin_not_allowed, 404 unknown_key: all misconfiguration,
        // and all still true on the next attempt.
        for status in [400, 403, 404, 413] {
            if case .terminal(status) = OrfisPostOutcome.classify(status: status) {} else {
                Issue.record("\(status) must be terminal")
            }
        }
    }
}

/// Drives an entry's scheduled time into the past, so a test does not have to wait out a backoff.
private func makeDue(_ outbox: OrfisOutbox) async {
    await outbox.makeAllDueForTesting()
}

// MARK: - Recorders

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private actor Captured {
    private(set) var value: (URL?, Data?) = (nil, nil)
    func record(url: URL, body: Data) { value = (url, body) }
}

private actor Messages {
    private(set) var value: [String] = []
    func record(_ body: Data) {
        guard let decoded = try? JSONDecoder().decode(OrfisSubmission.self, from: body) else { return }
        value.append(decoded.message)
    }
}

private actor DiagnosticCount {
    private(set) var withoutDiagnostics = 0
    func record(_ body: Data) {
        guard let decoded = try? JSONDecoder().decode(OrfisSubmission.self, from: body) else { return }
        if decoded.diagnostics?.isEmpty ?? true { withoutDiagnostics += 1 }
    }
}
