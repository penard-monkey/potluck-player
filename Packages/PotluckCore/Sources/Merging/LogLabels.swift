// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache

/// How the app's log names a film, a show or an episode. The log goes into
/// bug reports, so it never holds a title, nor a title's own ID (a TMDB or
/// IMDb number looks the title up). It names the kind of ID and a short
/// hash of it: `film tmdb-3fa2c1`, `episode s1e3 of show tvdb-91be07`.
///
/// The hash is salted, so it cannot be worked back to an ID by hashing every
/// TMDB number; the app makes one salt per launch, which keeps a title's
/// label the same all through the minutes a report covers.
public struct LogLabels: Sendable {
    public let salt: UInt64

    public init(salt: UInt64) {
        self.salt = salt
    }

    /// A new salt each time.
    public static func random() -> LogLabels {
        LogLabels(salt: .random(in: .min ... .max))
    }

    /// `film tmdb-3fa2c1`.
    public func film(_ id: MovieID) -> String {
        "film \(tag(id.rawValue))"
    }

    /// `show tmdb-3fa2c1`.
    public func show(_ id: ShowID) -> String {
        "show \(tag(id.rawValue))"
    }

    /// `episode s1e3 of show tmdb-3fa2c1`; `episode with no number of …`.
    public func episode(_ number: EpisodeNumber?, of show: ShowID) -> String {
        "\(episode(number)) of \(self.show(show))"
    }

    /// `episode s1e3`, without the show: for lines where the show is already
    /// named.
    public func episode(_ number: EpisodeNumber?) -> String {
        number.map { "episode \($0)" } ?? "episode with no number"
    }

    /// The ID's kind (`tmdb`, `imdb`, `tvdb`, `copy`) and six hex digits.
    private func tag(_ rawID: String) -> String {
        let kind = rawID.prefix { $0 != ":" }
        let hash = Self.fnv1a(rawID, salt: salt)
        let digits = String(hash >> 40, radix: 16)
        return "\(kind)-\(String(repeating: "0", count: 6 - digits.count))\(digits)"
    }

    /// FNV-1a, 64 bits: stable from one launch to the next, unlike
    /// `hashValue`. It is a label, not a secret; the salt keeps it from
    /// being looked up.
    private static func fnv1a(_ text: String, salt: UInt64) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        let prime: UInt64 = 0x0000_0100_0000_01B3
        for shift in stride(from: 0, to: 64, by: 8) {
            hash = (hash ^ ((salt >> UInt64(shift)) & 0xFF)) &* prime
        }
        for byte in text.utf8 {
            hash = (hash ^ UInt64(byte)) &* prime
        }
        return hash
    }
}
