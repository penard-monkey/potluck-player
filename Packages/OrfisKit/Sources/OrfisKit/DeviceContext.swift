// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bret Hash. OrfisKit is MIT-licensed: see sdk-swift/LICENSE.

import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// What this device can honestly say about itself. Every field is optional because the server
/// fills gaps from request headers, and a field it cannot determine is better absent than guessed.
public struct OrfisDeviceContext: Codable, Sendable, Equatable {
    public var platform: String?
    public var osName: String?
    public var osVersion: String?
    public var deviceModel: String?
    public var locale: String?
    public var timezone: String?
    public var memoryGb: Double?
    public var immersive: Bool?

    public static func current() -> OrfisDeviceContext {
        var context = OrfisDeviceContext()
        context.osName = osName
        context.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
            .replacingOccurrences(of: "Version ", with: "")
        context.deviceModel = deviceModel
        context.platform = osName
        context.locale = Locale.current.identifier
        context.timezone = TimeZone.current.identifier
        context.memoryGb = (Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824)
            .rounded(toPlaces: 1)
        #if os(visionOS)
        // A visionOS app is by definition running on the device; the flag exists so a WebXR
        // submission from a browser can say the same thing about itself.
        context.immersive = true
        #endif
        return context
    }

    private static var osName: String {
        #if os(visionOS)
        "visionOS"
        #elseif os(macOS)
        "macOS"
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        #else
        "unknown"
        #endif
    }

    /// The machine identifier, mapped to a name a human recognizes where one is known.
    ///
    /// This matters more than it looks: Safari on visionOS reports a desktop-class user agent, so
    /// a Vision Pro submitting through a web view is indistinguishable from a Mac. A native
    /// submission is the one place the device can be named with certainty, so it names itself.
    ///
    /// The two platforms answer through different channels. On iOS and visionOS `uname` returns
    /// the model (`RealityDevice14,1`); on macOS it returns the CPU architecture (`arm64`), which
    /// says nothing about the machine, so the model comes from the `hw.model` sysctl instead.
    static var deviceModel: String {
        #if os(macOS)
        let raw = sysctlString("hw.model") ?? unameMachine
        #else
        let raw = unameMachine
        #endif
        return knownModels[raw] ?? raw
    }

    private static var unameMachine: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let bytes = withUnsafeBytes(of: &systemInfo.machine) { buffer in
            buffer.prefix(while: { $0 != 0 }).map { UInt8($0) }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let value = String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
        return value.isEmpty ? nil : value
    }

    private static let knownModels: [String: String] = [
        "RealityDevice14,1": "Apple Vision Pro",
        "RealityDevice14,2": "Apple Vision Pro",
    ]
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let divisor = pow(10.0, Double(places))
        return (self * divisor).rounded() / divisor
    }
}

/// The app's own version, used to tell "fixed in 1.4.3" from "still broken in 1.4.2".
public enum OrfisAppVersion {
    public static var current: String? {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (short, build) {
        case let (short?, build?): return "\(short) (\(build))"
        case let (short?, nil): return short
        case let (nil, build?): return build
        default: return nil
        }
    }
}
