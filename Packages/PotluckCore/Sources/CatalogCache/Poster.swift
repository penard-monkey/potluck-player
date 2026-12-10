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
    /// address carries none. `address` is the one of the remote's addresses
    /// to use, by default its first.
    public func posterURL(on remote: Remote, at address: RemoteAddress? = nil, maxHeight: Int? = nil) -> URL? {
        guard remote.id == remoteID else { return nil }
        return remote.imageURL(at: address, itemID: itemID, tag: posterTag, maxHeight: maxHeight)
    }
}

extension ShowCopy {
    /// The address of the show's poster on the remote that holds this copy,
    /// under the same conditions as a film's.
    public func posterURL(on remote: Remote, at address: RemoteAddress? = nil, maxHeight: Int? = nil) -> URL? {
        guard remote.id == remoteID else { return nil }
        return remote.imageURL(at: address, itemID: itemID, tag: posterTag, maxHeight: maxHeight)
    }
}

extension EpisodeCopy {
    /// The address of the episode's still image on the remote that holds
    /// this file, under the same conditions as a film's poster.
    public func imageURL(on remote: Remote, at address: RemoteAddress? = nil, maxHeight: Int? = nil) -> URL? {
        guard remote.id == remoteID else { return nil }
        return remote.imageURL(at: address, itemID: itemID, tag: imageTag, maxHeight: maxHeight)
    }
}

extension CollectionCopy {
    /// The address of the collection's poster on its remote, under the same
    /// conditions as a film's.
    public func posterURL(on remote: Remote, at address: RemoteAddress? = nil, maxHeight: Int? = nil) -> URL? {
        guard remote.id == remoteID else { return nil }
        return remote.imageURL(at: address, itemID: itemID, tag: posterTag, maxHeight: maxHeight)
    }
}

extension Remote {
    /// The address of a person's picture on this remote: `personID` and
    /// `tag` as this remote gave them in a credit. Nil with no tag.
    /// `address` is the one of the remote's addresses to use, by default its
    /// first.
    public func personImageURL(
        personID: String,
        tag: String?,
        at address: RemoteAddress? = nil,
        maxHeight: Int? = nil
    ) -> URL? {
        imageURL(at: address, itemID: personID, tag: tag, maxHeight: maxHeight)
    }

    /// The address of an item's main image, or nil when it has none.
    fileprivate func imageURL(at address: RemoteAddress?, itemID: String, tag: String?, maxHeight: Int?) -> URL? {
        guard let tag, let base = (address ?? firstAddress).url else { return nil }
        var components = URLComponents(
            url: base.appending(path: "Items/\(itemID)/Images/Primary"), resolvingAgainstBaseURL: false
        )
        var query = [URLQueryItem(name: "tag", value: tag), URLQueryItem(name: "quality", value: "90")]
        if let maxHeight { query.append(URLQueryItem(name: "maxHeight", value: String(maxHeight))) }
        components?.queryItems = query
        return components?.url
    }
}
