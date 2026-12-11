// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import OrfisKit

/// Sending feedback to the developers through Orfis. Configured once at
/// launch. With nothing to configure with, the app offers no feedback entry.
///
/// This is the only place that knows Orfis's keys and addresses. What
/// OrfisKit sends with a report:
/// - whether it is a bug or feedback, what the person wrote, and the email
///   address they gave for a reply, if any;
/// - the app's version, and the device: its model, system and version,
///   locale, time zone and memory;
/// - how long the form was open, and how long the report waited on the
///   device if it could not be sent at once;
/// - for a bug, the app's last ten minutes of log (`Log.swift`), unless the
///   person leaves it out. The log names no title, address or username.
/// Nothing about watch history, servers or logins is ever added to it, and
/// no `licenseRef` or `userRef` is set.
enum Feedback {
    /// Publishable Orfis product keys. They route a report to Potluck Player
    /// and scope its rate limit; they unlock nothing and are meant to ship in
    /// the app, so they are not secrets under "The repository is public".
    /// These are the production keys; only a release build uses them.
    private static let macKey = "pk_potluck-player_b7587010445bca15dc"   // Orfis: potluck-player · Mac app
    private static let iOSKey = "pk_potluck-player_d6326c03cf20c7a4d6"   // Orfis: potluck-player · iPhone and iPad app
    private static let productionURL = URL(string: "https://orfis.otterly.digital")!

    static let configuration: OrfisConfiguration? = {
        #if DEBUG
        // A debug build never reports into production. It sends only when
        // pointed at a laptop's Orfis (LaunchRequests.swift lists these).
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["POTLUCK_ORFIS_URL"].flatMap(URL.init(string:)),
              let key = environment["POTLUCK_ORFIS_KEY"], !key.isEmpty
        else { return nil }
        #else
        #if os(macOS)
        let key = macKey
        #else
        let key = iOSKey
        #endif
        guard !key.isEmpty else { return nil }
        let url = productionURL
        #endif
        return OrfisConfiguration(
            key: key,
            apiURL: url,
            logSubsystems: ["com.penard.potluckplayer"]   // Log.swift's subsystem
        )
    }()

    static var isAvailable: Bool { configuration != nil }

    /// Once, from the App's init.
    static func start() {
        guard let configuration else { return }
        Orfis.configure(configuration)
    }

    /// Sends anything an earlier attempt left waiting.
    static func sendWaiting() {
        guard isAvailable else { return }
        Task { await Orfis.shared.flushPending() }
    }

    #if DEBUG
    /// Sends a report without the form, for checks from a terminal
    /// (`POTLUCK_FEEDBACK_SEND`), and says what became of it. A debug build
    /// only ever has a laptop's Orfis to send to.
    static func send(bug: Bool, message: String) async -> String {
        guard isAvailable else { return "not sent: POTLUCK_ORFIS_URL and POTLUCK_ORFIS_KEY are not set" }
        do {
            switch try await Orfis.shared.submit(type: bug ? .bug : .feedback, message: message) {
            case .sent: return "sent"
            case .queued: return "saved on the device, to send later"
            }
        } catch {
            return "not sent: \(error.localizedDescription)"
        }
    }
    #endif
}
