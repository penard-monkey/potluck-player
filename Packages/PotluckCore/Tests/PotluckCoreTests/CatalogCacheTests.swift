// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Remotes
import Testing

@Suite struct CatalogCacheTests {
    typealias F = Fixtures

    @Test func aSavedCatalogIsServedAfterARelaunch() async throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = F.catalog(F.a, [
            F.copy(F.a, "a1", "Big Buck Bunny", year: 2008, tmdb: "10378", imdb: "tt1254207", runtime: 596),
            F.copy(F.a, "a2", "Tears of Steel", tmdb: "133701"),
        ])

        let first = CatalogCache(directory: directory)
        #expect(await first.catalogs.isEmpty)
        try await first.save(catalog)

        let second = CatalogCache(directory: directory)
        #expect(await second.catalogs == [catalog])
        #expect(await second.catalog(for: F.a)?.movies.count == 2)
        #expect(await second.catalog(for: F.b) == nil)
    }

    @Test func eachRemoteHasItsOwnCatalog() async throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = CatalogCache(directory: directory)
        try await cache.save(F.catalog(F.a, [F.copy(F.a, "a1", "Big Buck Bunny")]))
        try await cache.save(F.catalog(F.b, [F.copy(F.b, "b1", "Elephants Dream")]))
        #expect(await cache.catalogs.map(\.remoteID) == [F.a, F.b])

        // A refresh replaces one remote's films and leaves the other's.
        try await cache.save(F.catalog(F.a, []))
        #expect(await cache.catalog(for: F.a)?.movies.isEmpty == true)
        #expect(await cache.catalog(for: F.b)?.movies.count == 1)

        await cache.remove(F.b)
        #expect(await CatalogCache(directory: directory).catalogs.map(\.remoteID) == [F.a])
    }

    @Test func listenersHearWhenFilmsChange() async throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = CatalogCache(directory: directory)
        var updates = await cache.updates().makeAsyncIterator()
        #expect(await updates.next() == [])
        try await cache.save(F.catalog(F.a, [F.copy(F.a, "a1", "Big Buck Bunny")]))
        #expect(await updates.next()?.first?.movies.count == 1)
    }
}
