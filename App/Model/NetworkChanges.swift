// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Network

/// Tells when the device's network changes: joining or leaving a Wi-Fi
/// network, a VPN such as Tailscale going up or down.
enum NetworkChanges {
    /// One element for the network now, then one for each change, until the
    /// stream is no longer listened to.
    static func stream() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            let last = LastPath()
            monitor.pathUpdateHandler = { path in
                // The same path is announced again for small things (a
                // cost estimate); only the interfaces and status matter.
                let now = "\(path.status) \(path.availableInterfaces.map(\.name))"
                if last.replace(with: now) { continuation.yield() }
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.penard.potluckplayer.network"))
        }
    }
}

/// The last path announced. Only the monitor's queue touches it.
private final class LastPath: @unchecked Sendable {
    private var value: String?

    /// True when `new` differs from the last one.
    func replace(with new: String) -> Bool {
        defer { value = new }
        return value != new
    }
}
