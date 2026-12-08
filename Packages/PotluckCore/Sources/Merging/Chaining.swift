// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

/// Groups things that share an ID, carrying through a chain: when A and B
/// share one ID and B and C share another, all three are one group. Films
/// and shows are both matched this way.
enum Chaining {
    /// Groups the indices `0 ..< count`. `ids` gives the IDs an index can be
    /// matched on; one with none is a group of its own. Each group is in
    /// ascending order.
    static func groups<ID: Hashable>(count: Int, ids: (Int) -> [ID]) -> [[Int]] {
        // `group[i]` points towards the first member of the group that `i`
        // belongs to.
        var group = Array(0 ..< count)
        func root(_ index: Int) -> Int {
            var index = index
            while group[index] != index { index = group[index] }
            return index
        }
        var first: [ID: Int] = [:]
        for index in 0 ..< count {
            for id in ids(index) {
                if let other = first[id] {
                    let (a, b) = (root(other), root(index))
                    group[max(a, b)] = min(a, b)
                } else {
                    first[id] = index
                }
            }
        }
        return Dictionary(grouping: 0 ..< count, by: root).values.map { $0.sorted() }
    }
}
