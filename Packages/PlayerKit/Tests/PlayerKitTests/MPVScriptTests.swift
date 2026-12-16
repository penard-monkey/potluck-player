// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if canImport(Libmpv)
import Foundation
@testable import PlayerKit
import QuartzCore
import Synchronization
import Testing

/// mpv starts no script, its own built-in ones included. On the Mac they run
/// under LuaJIT, and the hardened runtime kills the app the first time
/// compiled Lua code runs (0.6.0 from TestFlight, through the stats
/// script). A newer MPVKit that adds a built-in script, or renames an
/// option, fails here.
@Suite struct MPVScriptTests {
    /// The built-in scripts of mpv 0.41, as their clients are named.
    private let builtIn = [
        "stats", "console", "auto_profiles", "select", "positioning", "commands", "context_menu",
        "osc", "ytdl_hook",
    ]

    @Test func noScriptRuns() async throws {
        let log = Mutex<[String]>([])
        let core = try #require(MPVCore(layer: CAMetalLayer(), logLevel: "debug") { signal in
            if case let .log(line) = signal { log.withLock { $0.append(line) } }
        })

        // A client that does exist answers: mpv's own, which the app holds.
        #expect(core.hasClient(named: "main"))
        for name in builtIn {
            #expect(!core.hasClient(named: name), "mpv started its built-in script \(name)")
        }

        // Any script, whatever its name, says so as it loads (at the debug level).
        try await Task.sleep(for: .seconds(1))
        let lines = log.withLock { $0 }
        #expect(lines.contains { $0.contains("Configuration:") }, "mpv's log never arrived")
        let loads = lines.filter { $0.range(of: #"Loading \w+ script"#, options: .regularExpression) != nil }
        #expect(loads.isEmpty, "mpv loaded scripts: \(loads)")
    }
}
#endif
