// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// Text as the search compares it: case, accents and width set aside like
/// `MatchName`, and everything but letters and digits turned into spaces,
/// so `Spider-Man` is `spider man` and `Amélie` is `amelie`. Kept as UTF-8
/// bytes, searched with `memmem`.
struct SearchText: Sendable {
    let bytes: [UInt8]

    init(_ text: String) {
        bytes = Array(Self.normalized(text).utf8)
    }

    init(joining texts: [String]) {
        // A line break never appears in a word, so no word is found across
        // two texts.
        bytes = Array(texts.map(Self.normalized).joined(separator: "\n").utf8)
    }

    private init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The same text with the spaces taken out, so `spiderman` finds
    /// `Spider-Man` and `oceans` finds `Ocean's`.
    var compact: SearchText {
        SearchText(bytes: bytes.filter { $0 != 0x20 })
    }

    var isEmpty: Bool { bytes.isEmpty }

    func contains(_ word: [UInt8]) -> Bool {
        guard !word.isEmpty else { return true }
        guard word.count <= bytes.count else { return false }
        return bytes.withUnsafeBytes { haystack in
            word.withUnsafeBytes { needle in
                memmem(haystack.baseAddress, haystack.count, needle.baseAddress, needle.count) != nil
            }
        }
    }

    func hasPrefix(_ word: [UInt8]) -> Bool {
        bytes.starts(with: word)
    }

    /// True when `word` is found at the start of a word.
    func containsWordStart(_ word: [UInt8]) -> Bool {
        guard !word.isEmpty else { return true }
        if hasPrefix(word) { return true }
        var space: [UInt8] = [0x20]
        space.append(contentsOf: word)
        return contains(space)
    }

    /// The words of a query, each as `SearchText` makes it.
    static func words(_ query: String) -> [[UInt8]] {
        normalized(query).split(separator: " ").map { Array($0.utf8) }
    }

    static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        // Most text is plain ASCII once folded: go byte by byte.
        if folded.utf8.allSatisfy({ $0 < 0x80 }) {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(folded.utf8.count)
            var pendingSpace = false
            for byte in folded.utf8 {
                let isLetterOrDigit = (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x41 && byte <= 0x5A)
                if isLetterOrDigit {
                    if pendingSpace, !bytes.isEmpty { bytes.append(0x20) }
                    pendingSpace = false
                    bytes.append(byte)
                } else {
                    pendingSpace = true
                }
            }
            return String(decoding: bytes, as: UTF8.self)
        }
        var result = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if pendingSpace, !result.isEmpty { result.append(" ") }
                pendingSpace = false
                result.append(scalar)
            } else {
                pendingSpace = true
            }
        }
        return String(result)
    }
}

/// A sort title made to sort by plain comparison: folded like the search,
/// with runs of digits padded so `2` comes before `10`.
enum SortTitle {
    static func make(_ title: String) -> String {
        let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var result = ""
        var digits = ""
        func flush() {
            if !digits.isEmpty {
                result += String(repeating: "0", count: max(0, 10 - digits.count)) + digits
                digits = ""
            }
        }
        for character in folded {
            if character.isASCII, character.isNumber {
                digits.append(character)
            } else {
                flush()
                result.append(character)
            }
        }
        flush()
        return result
    }
}
