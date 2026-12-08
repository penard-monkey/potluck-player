// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes

extension MovieCopy {
    /// The address of this copy's poster on the remote that holds it, or nil
    /// when the server has no poster for it. `remote` must be the copy's own
    /// remote. A Jellyfin server hands out images without a token, so the
    /// address carries none.
    public func posterURL(on remote: Remote, maxHeight: Int? = nil) -> URL? {
        guard remote.id == remoteID, let posterTag, let base = remote.address.url else { return nil }
        var components = URLComponents(
            url: base.appending(path: "Items/\(itemID)/Images/Primary"), resolvingAgainstBaseURL: false
        )
        var query = [URLQueryItem(name: "tag", value: posterTag), URLQueryItem(name: "quality", value: "90")]
        if let maxHeight { query.append(URLQueryItem(name: "maxHeight", value: String(maxHeight))) }
        components?.queryItems = query
        return components?.url
    }
}
