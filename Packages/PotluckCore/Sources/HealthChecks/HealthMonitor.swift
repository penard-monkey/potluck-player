// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes

/// Checks each remote every few seconds and measures how fast it responds.
///
/// A check is one small request that needs a valid token. An answer means
/// online, a refused token means needs sign-in, and anything else (refused
/// connection, no answer within the timeout, a server error) means offline.
/// Remotes are checked side by side, so one that hangs does not hold up the
/// others.
public actor HealthMonitor {
    public struct Settings: Sendable {
        /// The pause between two rounds of checks.
        public var interval: Duration
        /// How long a remote has to answer before it counts as offline.
        public var timeout: Duration
        /// How many recent response times the reported one is the middle of.
        public var sampleCount: Int

        public init(interval: Duration = .seconds(5), timeout: Duration = .seconds(3), sampleCount: Int = 5) {
            self.interval = interval
            self.timeout = timeout
            self.sampleCount = max(1, sampleCount)
        }
    }

    private let settings: Settings
    private let remoteIDs: @Sendable () async -> [RemoteID]
    private let probe: @Sendable (RemoteID) async -> ProbeResult
    private let now: @Sendable () -> Date
    private let lastSeenFile: URL?

    private var states: HealthSnapshot = [:]
    private var samples: [RemoteID: [Duration]] = [:]
    private var lastSeen: [RemoteID: Date] = [:]
    private var lastSeenSavedAt: Date = .distantPast
    private var loop: Task<Void, Never>?
    private let changes = Broadcast<HealthSnapshot>()

    /// Checks the remotes of `store` with their saved tokens.
    ///
    /// `lastSeenFile`, when given, keeps each remote's last-seen time between
    /// launches, so a remote that is offline at launch still shows when it
    /// last answered.
    public init(store: RemoteStore, settings: Settings = Settings(), lastSeenFile: URL? = nil) {
        let timeout = settings.timeout
        self.init(
            settings: settings,
            lastSeenFile: lastSeenFile,
            remoteIDs: { await store.remotes.map(\.id) },
            probe: { id in
                guard let connection = try? await store.connection(for: id) else { return .noAnswer }
                let clock = ContinuousClock()
                let start = clock.now
                do {
                    try await connection.checkToken(timeout: timeout)
                    return .answered(in: clock.now - start)
                } catch RemoteError.unauthorized {
                    return .refusedToken
                } catch {
                    return .noAnswer
                }
            }
        )
    }

    /// Checks with a probe of the caller's own. Tests use it to play out
    /// remotes going offline and coming back without a server.
    public init(
        settings: Settings = Settings(),
        lastSeenFile: URL? = nil,
        remoteIDs: @escaping @Sendable () async -> [RemoteID],
        probe: @escaping @Sendable (RemoteID) async -> ProbeResult,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings
        self.lastSeenFile = lastSeenFile
        self.remoteIDs = remoteIDs
        self.probe = probe
        self.now = now
        if let lastSeenFile, let data = try? Data(contentsOf: lastSeenFile),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data)
        {
            for (id, date) in saved { lastSeen[RemoteID(rawValue: id)] = date }
        }
    }

    // MARK: Reading

    /// Every remote's health as of its last check.
    public var snapshot: HealthSnapshot { states }

    public func health(of id: RemoteID) -> RemoteHealth {
        states[id] ?? .unknown
    }

    /// The snapshot now, then again each time a remote changes state
    /// (online, offline, needs sign-in). A response time that only moved is
    /// not announced; read `snapshot` for the latest one.
    public func updates() -> AsyncStream<HealthSnapshot> {
        changes.stream(startingWith: states)
    }

    // MARK: Checking

    /// Starts checking every few seconds, beginning now.
    public func start() {
        guard loop == nil else { return }
        let interval = settings.interval
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkAll()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        saveLastSeen(force: true)
    }

    /// Checks every remote once, now, and returns the result.
    @discardableResult
    public func checkAll() async -> HealthSnapshot {
        let ids = await remoteIDs()
        forget(except: Set(ids))
        await check(ids)
        return states
    }

    /// Checks some remotes once, now. Playback calls it when a stream fails,
    /// so the next copy is chosen on fresh information.
    @discardableResult
    public func check(_ ids: [RemoteID]) async -> HealthSnapshot {
        let probe = probe
        await withTaskGroup(of: (RemoteID, ProbeResult).self) { group in
            for id in ids {
                group.addTask { await (id, probe(id)) }
            }
            for await (id, result) in group {
                record(result, for: id)
            }
        }
        return states
    }

    private func record(_ result: ProbeResult, for id: RemoteID) {
        let health: RemoteHealth
        switch result {
        case let .answered(responseTime):
            var recent = samples[id] ?? []
            recent.append(responseTime)
            recent.removeFirst(max(0, recent.count - settings.sampleCount))
            samples[id] = recent
            lastSeen[id] = now()
            health = .online(responseTime: recent.sorted()[recent.count / 2])
        case .refusedToken:
            samples[id] = nil
            lastSeen[id] = now()
            health = .needsSignIn
        case .noAnswer:
            samples[id] = nil
            health = .offline(lastSeen: lastSeen[id])
        }

        let before = states[id]
        states[id] = health
        let changed = before.map { !$0.isSameState(as: health) } ?? true
        saveLastSeen(force: changed)
        if changed { changes.send(states) }
    }

    private func forget(except current: Set<RemoteID>) {
        let gone = Set(states.keys).union(samples.keys).union(lastSeen.keys).subtracting(current)
        guard !gone.isEmpty else { return }
        let announced = gone.contains { states[$0] != nil }
        for id in gone {
            states[id] = nil
            samples[id] = nil
            lastSeen[id] = nil
        }
        saveLastSeen(force: true)
        if announced { changes.send(states) }
    }

    /// Writes last-seen times at most once a minute, or at once when forced.
    private func saveLastSeen(force: Bool) {
        guard let lastSeenFile else { return }
        let date = now()
        guard force || date.timeIntervalSince(lastSeenSavedAt) >= 60 else { return }
        lastSeenSavedAt = date
        let saved = Dictionary(uniqueKeysWithValues: lastSeen.map { ($0.key.rawValue, $0.value) })
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(
            at: lastSeenFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: lastSeenFile, options: .atomic)
    }
}
