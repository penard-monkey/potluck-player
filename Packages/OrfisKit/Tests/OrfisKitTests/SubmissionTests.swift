// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bret Hash. OrfisKit is MIT-licensed: see sdk-swift/LICENSE.

import Foundation
import Testing
@testable import OrfisKit

/// A client whose queue lives in a throwaway directory and that starts no network monitor, so a
/// test never touches the real Application Support or fires on the machine's actual Wi-Fi.
func makeTestClient(session: URLSession = .shared) -> Orfis {
    Orfis(session: session, outbox: makeTestOutbox(), monitorsReachability: false)
}

func makeTestOutbox() -> OrfisOutbox {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("orfis-tests-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("outbox.json")
    try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    return OrfisOutbox(fileURL: url)
}

@Suite("Submission")
struct SubmissionTests {
    @Test("refuses to submit before configuration")
    func notConfigured() async {
        let client = makeTestClient()
        await #expect(throws: OrfisError.self) {
            try await client.submit(type: .bug, message: "a long enough message to pass validation")
        }
    }

    @Test("rejects a message shorter than the server would accept")
    func tooShort() async throws {
        let client = makeTestClient()
        await client.setConfiguration(.init(key: "pk_test_abcdefgh", apiURL: URL(string: "https://example.invalid")!))

        await #expect(throws: OrfisError.self) {
            try await client.submit(type: .feedback, message: "broken")
        }
    }

    @Test("device context names the platform and model")
    func deviceContext() {
        let device = OrfisDeviceContext.current()
        #expect(device.osName != nil)
        #expect(device.deviceModel?.isEmpty == false)
        #expect(device.locale?.isEmpty == false)
        #expect((device.memoryGb ?? 0) > 0)
    }

    @Test("the surface defaults to the platform being built for")
    func surface() {
        #if os(macOS)
        #expect(OrfisSurface.current == .macOSNative)
        #elseif os(visionOS)
        #expect(OrfisSurface.current == .visionOS)
        #endif
    }

    @Test("feedback submissions carry no log lines")
    func feedbackHasNoLogs() async {
        let client = makeTestClient()
        await client.setConfiguration(.init(key: "pk_test_abcdefgh", apiURL: URL(string: "https://example.invalid")!))
        let preview = await client.previewDiagnostics(for: .feedback)
        #expect(preview.streams.isEmpty)
    }

    @Test("log entries are trimmed to the byte budget")
    func trimming() {
        let fat = String(repeating: "x", count: 900)
        let entries = (0..<600).map {
            OrfisLogEntry(t: $0, level: "info", subsystem: "test", category: "c", text: fat)
        }
        let kept = OrfisDiagnostics.trimToBudget(entries)
        let encoded = try! JSONEncoder().encode(kept)

        #expect(encoded.count <= OrfisDiagnostics.maxBytes)
        #expect(kept.count < entries.count)
        // Oldest go first, so the lines nearest the failure survive.
        #expect(kept.last == entries.last)
    }

    @Test("an over-long log line is truncated with a visible marker")
    func truncation() {
        let text = String(repeating: "y", count: OrfisDiagnostics.maxTextLength + 500)
        let result = OrfisDiagnostics.truncate(text)
        #expect(result.count < text.count)
        #expect(result.contains("+500 chars"))
    }

    /// Runs only when pointed at a live server, so `swift test` stays offline by default:
    ///   ORFIS_TEST_API=http://localhost:4100 ORFIS_TEST_KEY=pk_… swift test
    @Test("submits to a live server", .enabled(if: ProcessInfo.processInfo.environment["ORFIS_TEST_KEY"] != nil))
    func liveSubmission() async throws {
        let env = ProcessInfo.processInfo.environment
        let client = makeTestClient()
        await client.setConfiguration(
            .init(
                key: env["ORFIS_TEST_KEY"]!,
                apiURL: URL(string: env["ORFIS_TEST_API"] ?? "http://localhost:4100")!,
                surface: .visionOS,
                licenseRef: "lic_test_swift"
            ))

        // Unique per run: the server collapses an identical message from the same product into
        // the first submission, so a fixed string would silently assert against a stale row.
        let nonce = UUID().uuidString.prefix(8)
        let outcome = try await client.submit(
            type: .bug,
            message: "Submitted by OrfisKit run \(nonce) from the Swift test suite with api_key=sk_live_shouldvanish.",
            elapsedMs: 5_000
        )
        // Against a live server this must actually land — a `queued` result here would mean the
        // suite was quietly passing on a buffered submission that never reached anything.
        guard case let .sent(id) = outcome else {
            Issue.record("expected a live submission to be accepted, got \(outcome)")
            return
        }
        #expect(!id.isEmpty)
    }
}
