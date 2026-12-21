// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import CatalogCache
import Remotes

/// Whether a server's conversion keeps an HDR or Dolby Vision film's
/// colours: Jellyfin tone-maps it to SDR only when the server's settings
/// let it (`VideoInfo.converted(by:)`). The player's Quality menu and the
/// download sizes say so when they would not.
extension AppModel {
    /// What the server holding a copy makes of its picture when it
    /// converts it; nil until the server's settings are known, and for a
    /// copy that is not HDR. Asks the server once a launch.
    func convertedPicture(of video: VideoInfo?, on remoteID: RemoteID) -> ConvertedPicture? {
        guard let video, video.isHDR else { return nil }
        #if DEBUG
        if let pretended = Self.pretendedEncoding { return video.converted(by: pretended) }
        #endif
        guard let encoding = serverEncodings[remoteID] else {
            readEncoding(of: remoteID)
            return nil
        }
        return video.converted(by: encoding)
    }

    /// The same, waiting for the server's settings if they are not known
    /// yet (a few seconds at most): for the player, before it starts a
    /// conversion.
    func convertedPicture(of video: VideoInfo?, from connection: RemoteConnection) async -> ConvertedPicture? {
        guard let video, video.isHDR else { return nil }
        #if DEBUG
        if let pretended = Self.pretendedEncoding { return video.converted(by: pretended) }
        #endif
        let id = connection.remote.id
        if serverEncodings[id] == nil, let encoding = try? await connection.encoding() {
            serverEncodings[id] = encoding
            askingForEncoding.insert(id)
            Log.playback("\(logName(id)) converts with \(encoding.hardwareAcceleration) acceleration, tone mapping \(encoding.toneMapping ? "on" : "off")")
        }
        return serverEncodings[id].map { video.converted(by: $0) }
    }

    private func readEncoding(of remoteID: RemoteID) {
        guard !askingForEncoding.contains(remoteID) else { return }
        askingForEncoding.insert(remoteID)
        Task {
            if let connection = try? await store.connection(for: remoteID), let encoding = try? await connection.encoding() {
                serverEncodings[remoteID] = encoding
            }
            // One that failed is not asked again from a menu; the player
            // asks again when it converts.
        }
    }
}

extension ConvertedPicture {
    /// What the Quality menu and the download sizes say of the smaller
    /// sizes, when their colours are off.
    var note: String? {
        switch self {
        case .wrongColours:
            "This server converts Dolby Vision without tone mapping: at smaller sizes the colours turn purple and green. Original shows them right."
        case .faded:
            "This server converts HDR without tone mapping: at smaller sizes the picture looks faded. Original shows it right."
        case .sdr, .toneMapped:
            nil
        }
    }

    /// A few words beside a smaller size, where a whole line does not fit.
    var shortNote: String? {
        switch self {
        case .wrongColours: "Wrong colours"
        case .faded: "Faded colours"
        case .sdr, .toneMapped: nil
        }
    }
}
