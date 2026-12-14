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
/// connection, no answer within the timeout, a server error) means no answer.
/// Remotes are checked side by side, so one that hangs does not hold up the
/// others.
///
/// A remote that answered and then stops answering is not offline at once:
/// networks blip, more so away from home. It is reconnecting for a grace
/// window (`Settings.offlineAfter`), checked more often
/// (`Settings.reconnectingInterval`), and counts as offline only when it has
/// not answered for the whole window. An answer at any point ends the
/// window. A remote that has not answered since launch has no window: it is
/// offline at its first check, as before. There is no shortcut for a refused
/// connection: a server restarting or waking refuses for a moment too.
///
/// A remote with several addresses is checked at the one in use. When that
/// one stops answering, every address is tried before the remote counts as
/// offline. Every address is also tried now and then
/// (`Settings.addressRecheckInterval`), and at once after `recheckAddresses()`,
/// which the app calls when the network changes. Of the addresses that
/// answer, one on the local network is always chosen over any other, even a
/// faster one; among the same kind, the fastest. The response time reported
/// is the chosen address's.
public actor HealthMonitor {
    public struct Settings: Sendable {
        /// The pause between two rounds of checks.
        public var interval: Duration
        /// How long a remote has to answer before it counts as offline.
        public var timeout: Duration
        /// How many recent response times the reported one is the middle of.
        public var sampleCount: Int
        /// How often every address of a remote with several is tried, while
        /// the one in use keeps answering.
        public var addressRecheckInterval: Duration
        /// How long a remote that answered before has to go without
        /// answering before it counts as offline. Until then it is
        /// reconnecting, and its titles stay playable.
        public var offlineAfter: Duration
        /// The pause between two rounds of checks while a remote is
        /// reconnecting.
        public var reconnectingInterval: Duration

        public init(
            interval: Duration = .seconds(5),
            timeout: Duration = .seconds(3),
            sampleCount: Int = 5,
            addressRecheckInterval: Duration = .seconds(60),
            offlineAfter: Duration = .seconds(45),
            reconnectingInterval: Duration = .seconds(2)
        ) {
            self.interval = interval
            self.timeout = timeout
            self.sampleCount = max(1, sampleCount)
            self.addressRecheckInterval = addressRecheckInterval
            self.offlineAfter = offlineAfter
            self.reconnectingInterval = min(reconnectingInterval, interval)
        }
    }

    private let settings: Settings
    private let remoteAddresses: @Sendable () async -> [RemoteID: [RemoteAddress]]
    private let probe: @Sendable (RemoteID, RemoteAddress) async -> ProbeResult
    private let use: @Sendable (RemoteID, RemoteAddress) async -> Void
    private let now: @Sendable () -> Date

    private let lastSeenFile: URL?

    private var states: HealthSnapshot = [:]
    private var samples: [RemoteID: [Duration]] = [:]
    private var lastSeen: [RemoteID: Date] = [:]
    private var lastSeenSavedAt: Date = .distantPast
    /// The address each remote answered at last.
    private var inUse: [RemoteID: RemoteAddress] = [:]
    /// When every address of a remote was last tried.
    private var triedAllAt: [RemoteID: ContinuousClock.Instant] = [:]
    private var loop: Task<Void, Never>?
    private let changes = Broadcast<HealthSnapshot>()

    /// Checks the remotes of `store` with their saved tokens, and tells the
    /// store which address to use.
    ///
    /// `lastSeenFile`, when given, keeps each remote's last-seen time between
    /// launches, so a remote that is offline at launch still shows when it
    /// last answered.
    public init(store: RemoteStore, settings: Settings = Settings(), lastSeenFile: URL? = nil) {
        let timeout = settings.timeout
        self.init(
            settings: settings,
            lastSeenFile: lastSeenFile,
            remoteAddresses: {
                Dictionary(uniqueKeysWithValues: await store.remotes.map { ($0.id, $0.addresses) })
            },
            probe: { id, address in
                guard let connection = try? await store.connection(for: id, at: address) else { return .noAnswer }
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
            },
            use: { id, address in await store.use(address, for: id) }
        )
    }

    /// Checks with a probe of the caller's own. Tests use it to play out
    /// remotes and their addresses going offline and coming back without a
    /// server.
    public init(
        settings: Settings = Settings(),
        lastSeenFile: URL? = nil,
        remoteAddresses: @escaping @Sendable () async -> [RemoteID: [RemoteAddress]],
        probe: @escaping @Sendable (RemoteID, RemoteAddress) async -> ProbeResult,
        use: @escaping @Sendable (RemoteID, RemoteAddress) async -> Void = { _, _ in },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings
        self.lastSeenFile = lastSeenFile
        self.remoteAddresses = remoteAddresses
        self.probe = probe
        self.use = use
        self.now = now
        if let lastSeenFile, let data = try? Data(contentsOf: lastSeenFile),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data)
        {
            for (id, date) in saved { lastSeen[RemoteID(rawValue: id)] = date }
        }
    }

    /// Checks remotes of one address each with a probe of the caller's own.
    public init(
        settings: Settings = Settings(),
        lastSeenFile: URL? = nil,
        remoteIDs: @escaping @Sendable () async -> [RemoteID],
        probe: @escaping @Sendable (RemoteID) async -> ProbeResult,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let address = RemoteAddress(host: "127.0.0.1", port: 8096)
        self.init(
            settings: settings,
            lastSeenFile: lastSeenFile,
            remoteAddresses: { Dictionary(uniqueKeysWithValues: await remoteIDs().map { ($0, [address]) }) },
            probe: { id, _ in await probe(id) },
            now: now
        )
    }

    // MARK: Reading

    /// Every remote's health as of its last check.
    public var snapshot: HealthSnapshot { states }

    public func health(of id: RemoteID) -> RemoteHealth {
        states[id] ?? .unknown
    }

    /// The snapshot now, then again each time a remote changes state
    /// (online, reconnecting, offline, needs sign-in). A response time that only moved is
    /// not announced; read `snapshot` for the latest one.
    public func updates() -> AsyncStream<HealthSnapshot> {
        changes.stream(startingWith: states)
    }

    /// The address a remote last answered at, if it has answered.
    public func address(of id: RemoteID) -> RemoteAddress? {
        inUse[id]
    }

    // MARK: Checking

    /// Starts checking every few seconds, beginning now.
    /// While a remote is reconnecting, the rounds come faster.
    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let pause = await self?.checkAndPause() else { return }
                try? await Task.sleep(for: pause)
            }
        }
    }

    private func checkAndPause() async -> Duration {
        await checkAll()
        let reconnecting = states.values.contains { if case .reconnecting = $0 { true } else { false } }
        return reconnecting ? settings.reconnectingInterval : settings.interval
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        saveLastSeen(force: true)
    }

    /// Checks every remote once, now, and returns the result.
    @discardableResult
    public func checkAll() async -> HealthSnapshot {
        let addresses = await remoteAddresses()
        forget(except: Set(addresses.keys))
        await check(addresses)
        return states
    }

    /// Tries every address of every remote, now, and uses the best that
    /// answers. Call it when the network changes: coming home, a server's
    /// address on the local network answers again and is chosen over the
    /// one used while away.
    @discardableResult
    public func recheckAddresses() async -> HealthSnapshot {
        triedAllAt = [:]
        return await checkAll()
    }

    /// Checks some remotes once, now. Playback calls it when a stream fails,
    /// so the next copy is chosen on fresh information.
    @discardableResult
    public func check(_ ids: [RemoteID]) async -> HealthSnapshot {
        let all = await remoteAddresses()
        await check(all.filter { ids.contains($0.key) })
        return states
    }

    private func check(_ remotes: [RemoteID: [RemoteAddress]]) async {
        let plans = remotes.map { id, addresses in (id, plan(for: id, addresses: addresses)) }
        let probe = probe
        await withTaskGroup(of: (RemoteID, Outcome).self) { group in
            for (id, plan) in plans {
                group.addTask { await (id, Self.run(plan, probe: { await probe(id, $0) })) }
            }
            for await (id, outcome) in group {
                await record(outcome, for: id)
            }
        }
    }

    // MARK: Choosing an address

    /// What one check of a remote tries.
    private struct Plan: Sendable {
        /// Tried first, alone; the others only when it does not answer.
        var current: RemoteAddress?
        /// Every address, in the remote's order.
        var all: [RemoteAddress]
    }

    /// What one check of a remote found, and at which address.
    private struct Outcome: Sendable {
        var result: ProbeResult
        var address: RemoteAddress?
        var triedAll: Bool
    }

    private func plan(for id: RemoteID, addresses: [RemoteAddress]) -> Plan {
        guard addresses.count > 1 else { return Plan(current: nil, all: addresses) }
        let due = triedAllAt[id].map { ContinuousClock.now - $0 >= settings.addressRecheckInterval } ?? true
        let current = inUse[id].flatMap { addresses.contains($0) ? $0 : nil }
        return Plan(current: due ? nil : current, all: addresses)
    }

    private static func run(
        _ plan: Plan,
        probe: @escaping @Sendable (RemoteAddress) async -> ProbeResult
    ) async -> Outcome {
        if let current = plan.current {
            let result = await probe(current)
            if result != .noAnswer { return Outcome(result: result, address: current, triedAll: false) }
            // The address in use stopped answering: try the others.
        }
        if plan.all.count == 1, let only = plan.all.first {
            let result = await probe(only)
            return Outcome(result: result, address: result == .noAnswer ? nil : only, triedAll: true)
        }
        let results = await withTaskGroup(of: (Int, ProbeResult).self) { group in
            for (index, address) in plan.all.enumerated() {
                group.addTask { await (index, probe(address)) }
            }
            var results: [(Int, ProbeResult)] = []
            for await result in group { results.append(result) }
            return results
        }
        let tried = results.map { (address: plan.all[$0.0], result: $0.1, order: $0.0) }
        guard let best = choose(from: tried) else {
            return Outcome(result: .noAnswer, address: nil, triedAll: true)
        }
        return Outcome(result: best.result, address: best.address, triedAll: true)
    }

    /// The best of what answered: an answer over a refused token (an address
    /// that now leads to another server refuses it), then the local network
    /// over anything else, then the fastest, then the remote's own order.
    public static func choose(
        from tried: [(address: RemoteAddress, result: ProbeResult, order: Int)]
    ) -> (address: RemoteAddress, result: ProbeResult)? {
        func rank(_ entry: (address: RemoteAddress, result: ProbeResult, order: Int)) -> (Int, Int, Duration, Int)? {
            switch entry.result {
            case let .answered(time): (0, entry.address.network == .local ? 0 : 1, time, entry.order)
            case .refusedToken: (1, entry.address.network == .local ? 0 : 1, .zero, entry.order)
            case .noAnswer: nil
            }
        }
        return tried
            .compactMap { entry in rank(entry).map { (entry, $0) } }
            .min { $0.1 < $1.1 }
            .map { ($0.0.address, $0.0.result) }
    }

    private func record(_ outcome: Outcome, for id: RemoteID) async {
        let result = outcome.result
        if outcome.triedAll { triedAllAt[id] = .now }
        if outcome.triedAll, outcome.address == nil {
            // No address answers: the next check tries them all at once.
            inUse[id] = nil
        } else if let address = outcome.address, inUse[id] != address {
            // Another path: earlier response times say nothing about it.
            if inUse[id] != nil { samples[id] = nil }
            inUse[id] = address
            await use(id, address)
        }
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
            health = withoutAnswer(id, after: states[id])
        }

        let before = states[id]
        states[id] = health
        let changed = before.map { !$0.isSameState(as: health) } ?? true
        saveLastSeen(force: changed)
        if changed { changes.send(states) }
    }

    /// The state of a remote that did not answer, given its state before.
    private func withoutAnswer(_ id: RemoteID, after before: RemoteHealth?) -> RemoteHealth {
        let date = now()
        switch before {
        case let .online(time):
            // It answered at the last check: a blip until it lasts.
            return .reconnecting(since: date, lastResponseTime: time)
        case let .reconnecting(since, time):
            let window = settings.offlineAfter
            let waited = Duration.milliseconds(Int64((date.timeIntervalSince(since) * 1000).rounded()))
            return waited < window ? .reconnecting(since: since, lastResponseTime: time) : .offline(lastSeen: lastSeen[id])
        case .unknown, .offline, .needsSignIn, nil:
            return .offline(lastSeen: lastSeen[id])
        }
    }

    private func forget(except current: Set<RemoteID>) {
        let gone = Set(states.keys).union(samples.keys).union(lastSeen.keys).union(inUse.keys).subtracting(current)
        guard !gone.isEmpty else { return }
        let announced = gone.contains { states[$0] != nil }
        for id in gone {
            states[id] = nil
            samples[id] = nil
            lastSeen[id] = nil
            inUse[id] = nil
            triedAllAt[id] = nil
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
