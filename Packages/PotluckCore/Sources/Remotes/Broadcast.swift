// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// Publishes values to any number of listeners, each with its own stream.
///
/// The core's stores use it to tell screens when something changed. A
/// listener that falls behind only keeps the newest value.
public final class Broadcast<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Value>.Continuation] = [:]

    public init() {}

    /// A new stream, starting with `initial` when given.
    public func stream(startingWith initial: Value? = nil) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        lock.withLock { continuations[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.continuations[id] = nil }
        }
        if let initial { continuation.yield(initial) }
        return stream
    }

    public func send(_ value: Value) {
        let current = lock.withLock { Array(continuations.values) }
        for continuation in current { continuation.yield(value) }
    }

    /// Ends every stream.
    public func finish() {
        let current = lock.withLock {
            let all = Array(continuations.values)
            continuations.removeAll()
            return all
        }
        for continuation in current { continuation.finish() }
    }
}
