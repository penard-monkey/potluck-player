// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The youngest age an age rating is meant for, so ratings from different
/// countries sort together: `G` and `TV-Y` before `PG`, before `PG-13` and
/// `12`, before `R` and `18`. A rating with a number in it (`FSK 16`,
/// `DE-16`, `15`) is read by the number.
public enum AgeRating {
    /// The youngest age the rating is meant for; nil for a rating that is
    /// not known or that says the title is not rated.
    public static func minimumAge(_ rating: String) -> Int? {
        let upper = rating.uppercased().trimmingCharacters(in: .whitespaces)
        if let age = known[upper] { return age }
        // Prefixed with a country: `US-PG-13`, `GB-15`.
        if let dash = upper.firstIndex(of: "-"), upper.distance(from: upper.startIndex, to: dash) == 2,
           let age = known[String(upper[upper.index(after: dash)...])] {
            return age
        }
        guard !unrated.contains(upper) else { return nil }
        // The last number in it: `FSK-16`, `DE-16`, `KR-15`, `12A`.
        let numbers = upper.split { !$0.isNumber }.compactMap { Int($0) }
        if let number = numbers.last, number <= 21 { return number }
        return nil
    }

    private static let unrated: Set<String> = ["NR", "NOT RATED", "UNRATED", "UR", "TV-NR", "APPROVED"]

    private static let known: [String: Int] = [
        // United States, films and television.
        "G": 0, "TV-Y": 0, "TV-G": 0, "TV-Y7": 7, "TV-Y7-FV": 7,
        "PG": 10, "TV-PG": 10, "PG-13": 13, "TV-14": 14,
        "R": 17, "TV-MA": 17, "NC-17": 18, "X": 18, "XXX": 18,
        // United Kingdom.
        "U": 0, "UC": 0, "12A": 12, "R18": 18,
        // Others written without a number.
        "ALL": 0, "AL": 0, "TP": 0, "E": 0, "EC": 0, "A": 18, "ADULT": 18, "M": 15, "MA15+": 15, "R18+": 18,
    ]
}
