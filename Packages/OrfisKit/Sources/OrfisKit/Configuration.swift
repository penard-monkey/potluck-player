// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bret Hash. OrfisKit is MIT-licensed: see sdk-swift/LICENSE.

import Foundation

/// Which product surface a submission came from. Mirrors the `SURFACES` list the server accepts;
/// an unknown value is rejected there, so this is an enum rather than a free string.
public enum OrfisSurface: String, Sendable, CaseIterable {
    case visionOS = "visionos"
    case macOSNative = "macos-native"
    case iOS = "ios"
    case webXR = "webxr"
    case quest
    case other

    /// The sensible default for the platform this build is running on.
    public static var current: OrfisSurface {
        #if os(visionOS)
        return .visionOS
        #elseif os(macOS)
        return .macOSNative
        #elseif os(iOS)
        return .iOS
        #else
        return .other
        #endif
    }
}

public enum OrfisFeedbackType: String, Sendable, CaseIterable, Identifiable {
    case feedback
    case bug

    public var id: String { rawValue }

    /// Shown on the single radio control. Deliberately two words, no jargon.
    public var label: String {
        switch self {
        case .feedback: "Feedback"
        case .bug: "Bug"
        }
    }
}

public struct OrfisConfiguration: Sendable {
    /// Publishable product key. Safe to ship inside the app binary — it routes a submission and
    /// scopes rate limits, and grants no read access to anything.
    public let key: String
    public let apiURL: URL
    public let surface: OrfisSurface

    /// Subsystems whose log lines are collected for a bug report. Empty means the app's own
    /// bundle identifier, which is almost always what you want; naming a framework's subsystem
    /// here would collect its lines too.
    public let logSubsystems: [String]

    /// How far back to reach in the log store when a bug is filed.
    public let logWindow: TimeInterval

    /// Set false to submit bug reports with device information only and no log lines.
    public let collectsDiagnostics: Bool

    /// Opaque identifiers the host app already knows. Never derived or invented by this SDK.
    public var licenseRef: String?
    public var userRef: String?

    public init(
        key: String,
        apiURL: URL,
        surface: OrfisSurface = .current,
        logSubsystems: [String] = [],
        logWindow: TimeInterval = 600,
        collectsDiagnostics: Bool = true,
        licenseRef: String? = nil,
        userRef: String? = nil
    ) {
        self.key = key
        self.apiURL = apiURL
        self.surface = surface
        self.logSubsystems = logSubsystems.isEmpty
            ? [Bundle.main.bundleIdentifier].compactMap { $0 }
            : logSubsystems
        self.logWindow = logWindow
        self.collectsDiagnostics = collectsDiagnostics
        self.licenseRef = licenseRef
        self.userRef = userRef
    }
}

public enum OrfisError: Error, LocalizedError, Sendable {
    case notConfigured
    case messageTooShort(minimum: Int)
    /// No longer thrown by `submit`: being over the hourly quota is a reason to wait, so a 429 is
    /// buffered and retried after the server's `Retry-After` instead of surfacing as a failure.
    case rateLimited
    case rejected(status: Int)
    /// Only thrown when a submission could neither be sent nor written to the queue.
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            "Orfis has not been configured. Call Orfis.configure(_:) before submitting."
        case let .messageTooShort(minimum):
            "Please write at least \(minimum) characters so we can act on it."
        case .rateLimited:
            "You have sent a few already. Try again a bit later."
        case .rejected:
            "We could not accept that one."
        case .transport:
            "We could not send that. Check your connection and try again."
        }
    }
}
