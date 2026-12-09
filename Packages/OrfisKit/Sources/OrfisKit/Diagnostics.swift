// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bret Hash. OrfisKit is MIT-licensed: see sdk-swift/LICENSE.

import Foundation
import OSLog

/// One captured log line, in the same shape the web SDK sends.
public struct OrfisLogEntry: Codable, Sendable, Equatable {
    public let t: Int
    public let level: String
    public let subsystem: String
    public let category: String
    public let text: String
}

/// A named stream of diagnostic entries. `kind` matches the server's `DIAGNOSTIC_KINDS`.
public struct OrfisDiagnosticStream: Codable, Sendable {
    public let kind: String
    public let entries: [OrfisLogEntry]
}

/// Reads the app's own recent log lines for a bug report.
///
/// Scope is `.currentProcessIdentifier`: this reads what this app wrote and nothing else. Lines
/// are filtered to the configured subsystems, scrubbed as they are read, and capped — so a chatty
/// app cannot turn a bug report into a log dump.
public enum OrfisDiagnostics {
    static let maxEntries = 400
    static let maxTextLength = 2_000
    /// Matches `DIAGNOSTICS_MAX_BYTES` on the server. Trimming here means the report is accepted
    /// rather than rejected for being oversized.
    static let maxBytes = 256 * 1024

    public static func collect(configuration: OrfisConfiguration) -> [OrfisDiagnosticStream] {
        guard configuration.collectsDiagnostics else { return [] }
        let entries = readLog(subsystems: configuration.logSubsystems, window: configuration.logWindow)
        guard !entries.isEmpty else { return [] }
        return [OrfisDiagnosticStream(kind: "oslog", entries: trimToBudget(entries))]
    }

    static func readLog(subsystems: [String], window: TimeInterval) -> [OrfisLogEntry] {
        #if os(macOS) || os(visionOS) || os(iOS)
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let since = store.position(date: Date().addingTimeInterval(-window))

            // Filtering in the predicate rather than in Swift keeps the store from materializing
            // every line this process ever wrote just so we can throw most of them away.
            let predicate = subsystems.isEmpty
                ? nil
                : NSPredicate(format: "subsystem IN %@", subsystems)

            let raw = try store.getEntries(with: [], at: since, matching: predicate)
            var collected: [OrfisLogEntry] = []

            for case let entry as OSLogEntryLog in raw {
                collected.append(
                    OrfisLogEntry(
                        t: Int(entry.date.timeIntervalSince1970 * 1000),
                        level: levelName(entry.level),
                        subsystem: entry.subsystem,
                        category: entry.category,
                        text: truncate(Scrubber.scrub(entry.composedMessage))
                    ))
                // Keep the most recent window rather than the first N: the interesting lines are
                // the ones just before the user reached for the feedback button.
                if collected.count > maxEntries { collected.removeFirst() }
            }
            return collected
        } catch {
            // A log store that will not open is not a reason to fail a bug report.
            return []
        }
        #else
        return []
        #endif
    }

    /// Drops oldest-first until the payload fits.
    static func trimToBudget(_ entries: [OrfisLogEntry]) -> [OrfisLogEntry] {
        var kept = entries
        let encoder = JSONEncoder()
        while kept.count > 1, let data = try? encoder.encode(kept), data.count > maxBytes {
            kept.removeFirst(max(1, kept.count / 10))
        }
        return kept
    }

    static func truncate(_ text: String) -> String {
        guard text.count > maxTextLength else { return text }
        let overflow = text.count - maxTextLength
        return String(text.prefix(maxTextLength)) + "… [+\(overflow) chars]"
    }

    static func levelName(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        case .undefined: "undefined"
        @unknown default: "unknown"
        }
    }
}
