// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Get
import Synchronization
import JellyfinAPI

/// Talks to one remote with its token.
///
/// Requests are built by the Jellyfin SDK, which also adds the authorization
/// header. Answers are read into the app's own small types rather than the
/// SDK's full ones: those fail to decode as a whole when a newer server sends
/// one value they do not know, and the app needs only a few fields.
///
/// Every failure is thrown as a `RemoteError`.
public final class RemoteConnection: Sendable {
    public let remote: Remote
    /// The address this connection talks to, one of the remote's.
    public let address: RemoteAddress
    private let client: JellyfinClient

    public static let defaultTimeout: Duration = .seconds(15)

    /// A connection to one of the remote's addresses, by default its first.
    public init(credential: Credential, identity: ClientIdentity, address: RemoteAddress? = nil) throws {
        let address = address ?? credential.remote.firstAddress
        // The token never goes over plain http to the internet.
        guard !address.needsHTTPS else { throw RemoteError.needsHTTPS }
        self.remote = credential.remote
        self.address = address
        self.client = try Self.client(
            at: address, identity: identity, deviceID: credential.remote.deviceID, token: credential.token
        )
    }

    /// A client of the Jellyfin SDK for an address.
    private static func client(
        at address: RemoteAddress,
        identity: ClientIdentity,
        deviceID: String,
        token: String? = nil
    ) throws -> JellyfinClient {
        guard let url = address.url else { throw RemoteError.invalidAddress }
        return JellyfinClient(
            configuration: .init(
                url: url,
                accessToken: token,
                client: identity.name,
                deviceName: identity.deviceName,
                deviceID: deviceID,
                version: identity.version
            ),
            sessionConfiguration: sessionConfiguration()
        )
    }

    /// Ephemeral sessions, with any protocol a test stands in for a server
    /// with first.
    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        let extra = testProtocols.withLock { $0 }
        if !extra.isEmpty {
            configuration.protocolClasses = extra + (configuration.protocolClasses ?? [])
        }
        return configuration
    }

    /// `URLProtocol` classes tests answer requests with. They only take
    /// requests to their own made-up hosts.
    static let testProtocols = Mutex<[AnyClass]>([])

    // MARK: Signing in and out

    /// The server's own ID and name, as it reports them to anyone.
    public struct ServerInfo: Decodable, Sendable, Hashable {
        public let Id: String
        public let ServerName: String?
    }

    /// Asks the server at an address who it is. Needs no token, and sends
    /// none.
    ///
    /// When the answer is not a Jellyfin server's, says what is wrong where
    /// it can: `wrongScheme` when the port answers to the other scheme
    /// (asked once more with it, still with no token), `notJellyfin` when
    /// something else answers, `untrustedCertificate` for a certificate the
    /// device does not trust.
    public static func serverInfo(
        at address: RemoteAddress,
        identity: ClientIdentity,
        timeout: Duration = defaultTimeout
    ) async throws -> ServerInfo {
        guard !address.needsHTTPS else { throw RemoteError.needsHTTPS }
        do {
            return try await plainServerInfo(at: address, identity: identity, timeout: timeout)
        } catch let error as RemoteError {
            guard error.mayBeWrongScheme else { throw error.asServerInfoProblem }
            var other = address
            other.scheme = address.scheme == .http ? .https : .http
            guard !other.needsHTTPS else { throw error.asServerInfoProblem }
            let answered: Bool
            do {
                _ = try await plainServerInfo(at: other, identity: identity, timeout: min(timeout, .seconds(5)))
                answered = true
            } catch RemoteError.untrustedCertificate where other.scheme == .https {
                // The port speaks https; its certificate is another matter.
                answered = true
            } catch {
                answered = false
            }
            if answered { throw RemoteError.wrongScheme(expected: other.scheme) }
            throw error.asServerInfoProblem
        }
    }

    private static func plainServerInfo(
        at address: RemoteAddress,
        identity: ClientIdentity,
        timeout: Duration
    ) async throws -> ServerInfo {
        let client = try client(at: address, identity: identity, deviceID: UUID().uuidString)
        return try await decoded(client, Paths.getPublicSystemInfo, timeout: timeout)
    }

    /// Signs in with a name and password and returns the login to save.
    ///
    /// `deviceIDs` gives the device ID to sign in as by server ID, for a
    /// server the profile already has; any other server gets a new one.
    ///
    /// Throws `RemoteError.unauthorized` when the server refuses them.
    public static func signIn(
        address: RemoteAddress,
        username: String,
        password: String,
        identity: ClientIdentity,
        deviceIDs: [String: String] = [:],
        timeout: Duration = defaultTimeout
    ) async throws -> Credential {
        let server = try await serverInfo(at: address, identity: identity, timeout: timeout)
        let deviceID = deviceIDs[server.Id] ?? UUID().uuidString
        let client = try client(at: address, identity: identity, deviceID: deviceID)
        let authentication: Authentication = try await decoded(
            client,
            Paths.authenticateUserByName(.init(pw: password, username: username)),
            timeout: timeout
        )
        return authentication.credential(at: address, server: server, deviceID: deviceID, username: username)
    }

    /// What a server answers to a sign-in, by password or Quick Connect.
    private struct Authentication: Decodable {
        struct User: Decodable {
            let Id: String
            let Name: String?
        }

        let AccessToken: String
        let User: User

        func credential(at address: RemoteAddress, server: ServerInfo, deviceID: String, username: String) -> Credential {
            let remote = Remote(
                address: address,
                serverID: server.Id,
                serverName: server.ServerName ?? address.description,
                userID: self.User.Id,
                username: self.User.Name ?? username,
                deviceID: deviceID
            )
            return Credential(remote: remote, token: AccessToken)
        }
    }

    // MARK: Quick Connect

    /// Whether the server at an address offers Quick Connect: signing in by
    /// approving a code on another device where the account is signed in.
    /// False for a server too old to have it (before Jellyfin 10.8).
    public static func quickConnectEnabled(
        at address: RemoteAddress,
        identity: ClientIdentity,
        timeout: Duration = defaultTimeout
    ) async throws -> Bool {
        guard !address.needsHTTPS else { throw RemoteError.needsHTTPS }
        let client = try client(at: address, identity: identity, deviceID: UUID().uuidString)
        do {
            return try await decoded(client, Paths.getQuickConnectEnabled, timeout: timeout)
        } catch RemoteError.server(status: 404), RemoteError.invalidResponse {
            return false
        }
    }

    /// A Quick Connect sign-in waiting for the person to approve its code.
    ///
    /// The secret is what the code's approval is fetched with, and the
    /// token with it: like a password, it never goes in the log or on the
    /// screen. Neither does the code, which is shown to the person only.
    public struct QuickConnectRequest: Sendable, Hashable {
        /// What the person types on the other device.
        public let code: String
        let secret: String
        public let address: RemoteAddress
        public let server: ServerInfo
        /// The device the server will issue the token to: the one the code
        /// was asked for with.
        public let deviceID: String
    }

    /// Asks the server for a Quick Connect code. `deviceID` is the device to
    /// sign in as: a remote's own when signing in to it again, else new.
    ///
    /// Throws `quickConnectDisabled` when the server has it turned off.
    public static func startQuickConnect(
        at address: RemoteAddress,
        identity: ClientIdentity,
        deviceID: String? = nil,
        timeout: Duration = defaultTimeout
    ) async throws -> QuickConnectRequest {
        let server = try await serverInfo(at: address, identity: identity, timeout: timeout)
        let deviceID = deviceID ?? UUID().uuidString
        let client = try client(at: address, identity: identity, deviceID: deviceID)

        struct Started: Decodable {
            let Code: String
            let Secret: String
        }

        let started: Started
        do {
            started = try await decoded(client, Request<Data>(path: "/QuickConnect/Initiate", method: "POST"), timeout: timeout)
        } catch RemoteError.unauthorized, RemoteError.server(status: 404) {
            // A server with Quick Connect off answers 401; one without it, 404.
            throw RemoteError.quickConnectDisabled
        }
        return QuickConnectRequest(code: started.Code, secret: started.Secret, address: address, server: server, deviceID: deviceID)
    }

    /// Whether the person has approved the code yet. Throws
    /// `quickConnectExpired` once the server no longer knows it (Jellyfin
    /// forgets a code after a few minutes).
    public static func isApproved(
        _ request: QuickConnectRequest,
        identity: ClientIdentity,
        timeout: Duration = defaultTimeout
    ) async throws -> Bool {
        struct State: Decodable {
            let Authenticated: Bool?
        }

        let client = try client(at: request.address, identity: identity, deviceID: request.deviceID)
        do {
            let state: State = try await decoded(client, Paths.getQuickConnectState(secret: request.secret), timeout: timeout)
            return state.Authenticated ?? false
        } catch RemoteError.server(status: 404), RemoteError.unauthorized {
            throw RemoteError.quickConnectExpired
        }
    }

    /// Asks every `interval` until the code is approved, then signs in and
    /// returns the login to save. Throws `quickConnectExpired` when the
    /// server forgets the code or `expiresAfter` passes, and
    /// `CancellationError` when the task is cancelled, as when the person
    /// leaves the form. A request that fails on the way is asked again; a
    /// few in a row end it.
    public static func waitForApproval(
        of request: QuickConnectRequest,
        identity: ClientIdentity,
        interval: Duration = .seconds(3),
        expiresAfter: Duration = .seconds(10 * 60),
        timeout: Duration = defaultTimeout
    ) async throws -> Credential {
        let clock = ContinuousClock()
        let deadline = clock.now + expiresAfter
        var failures = 0
        while true {
            try Task.checkCancellation()
            do {
                if try await isApproved(request, identity: identity, timeout: timeout) { break }
                failures = 0
            } catch RemoteError.quickConnectExpired {
                throw RemoteError.quickConnectExpired
            } catch let error as CancellationError {
                throw error
            } catch {
                failures += 1
                if failures >= 5 { throw error }
            }
            guard clock.now + interval < deadline else { throw RemoteError.quickConnectExpired }
            try await Task.sleep(for: interval)
        }
        return try await finishQuickConnect(request, identity: identity, timeout: timeout)
    }

    /// Signs in with an approved code and returns the login to save.
    public static func finishQuickConnect(
        _ request: QuickConnectRequest,
        identity: ClientIdentity,
        timeout: Duration = defaultTimeout
    ) async throws -> Credential {
        let client = try client(at: request.address, identity: identity, deviceID: request.deviceID)
        let authentication: Authentication
        do {
            authentication = try await decoded(
                client,
                Paths.authenticateWithQuickConnect(.init(secret: request.secret)),
                timeout: timeout
            )
        } catch RemoteError.server(status: 404) {
            throw RemoteError.quickConnectExpired
        }
        return authentication.credential(
            at: request.address, server: request.server, deviceID: request.deviceID, username: ""
        )
    }

    /// Ends the session on the server, which revokes the token.
    public func signOut(timeout: Duration = defaultTimeout) async throws {
        try await send(Paths.reportSessionEnded, timeout: timeout)
    }

    /// Approves another device's Quick Connect code as this connection's
    /// account, as Jellyfin's own apps do under Quick Connect in the user's
    /// settings. Potluck Player does not offer it; tests and debug builds
    /// use it with the dev servers' throwaway accounts.
    public func approveQuickConnect(code: String, timeout: Duration = defaultTimeout) async throws {
        _ = try await data(for: Paths.authorizeQuickConnect(code: code), timeout: timeout)
    }

    // MARK: Requests

    /// Asks the server who the token belongs to. The lightest request that
    /// needs a valid token: it throws `RemoteError.unauthorized` once the
    /// token is revoked or the account is gone.
    public func checkToken(timeout: Duration) async throws {
        _ = try await data(for: Paths.getCurrentUser, timeout: timeout)
    }

    /// The raw answer to an SDK request.
    public func data(for request: Request<some Any>, timeout: Duration = defaultTimeout) async throws -> Data {
        try await Self.mappingErrors {
            try await self.client.data(for: request) { $0.timeoutInterval = timeout.seconds }.value
        }
    }

    /// The answer to an SDK request, read into one of the app's own types.
    public func decoded<T: Decodable>(
        _ type: T.Type = T.self,
        for request: Request<some Any>,
        timeout: Duration = defaultTimeout
    ) async throws -> T {
        try await Self.decoded(client, request, timeout: timeout)
    }

    /// Sends an SDK request that has no answer to read.
    public func send(_ request: Request<Void>, timeout: Duration = defaultTimeout) async throws {
        try await Self.mappingErrors {
            _ = try await self.client.send(request) { $0.timeoutInterval = timeout.seconds }
        }
    }

    // MARK: Streaming

    /// The address of a film's file as it is on the server, with no
    /// converting, for a player engine to open. It carries the token, so it
    /// must not be logged or shown.
    public func directStreamURL(itemID: String, mediaSourceID: String?) -> URL? {
        var parameters = Paths.GetVideoStreamParameters()
        parameters.isStatic = true
        parameters.mediaSourceID = mediaSourceID ?? itemID
        parameters.deviceID = remote.deviceID
        return client.url(with: Paths.getVideoStream(itemID: itemID, parameters: parameters), queryAPIKey: true)
    }

    /// What the server is asked for when a film is sent to an AirPlay
    /// device. docs/player-engines.md says why each value was chosen.
    public enum AirPlayStream {
        /// H.264 only. A sender cannot ask a TV whether it decodes HEVC,
        /// and many AirPlay 2 TVs do not over AirPlay.
        public static let videoCodec = "h264"
        /// Enough for 1080p H.264 copied as it is from most files, and
        /// within what a TV on ordinary wifi keeps up with.
        public static let maxBitrate = 20_000_000
        /// 1080p. Every receiver takes it, and making 4K H.264 is more
        /// than most servers' processors keep up with.
        public static let maxWidth = 1920
        public static let maxHeight = 1080
        public static let audioCodec = "aac"
        /// 5.1 when the file has it; receivers mix it down themselves.
        public static let maxAudioChannels = 6
        public static let audioBitrate = 384_000
    }

    /// The address of the server's converted version of a film, as HLS
    /// (`master.m3u8`) that an AirPlay receiver can play: H.264 and AAC in
    /// MPEG-TS segments, at most 1080p. A file already in H.264 within these
    /// limits is copied rather than encoded again. The receiver fetches it
    /// from the server itself, so the address must be one the receiver can
    /// reach. It carries the token, so it must not be logged or shown.
    public func airPlayStreamURL(itemID: String, mediaSourceID: String?, playSessionID: String = UUID().uuidString) -> URL? {
        let query: [(String, String?)] = [
            ("MediaSourceId", mediaSourceID ?? itemID),
            ("DeviceId", remote.deviceID),
            ("PlaySessionId", playSessionID),
            ("VideoCodec", AirPlayStream.videoCodec),
            ("AudioCodec", AirPlayStream.audioCodec),
            ("SegmentContainer", "ts"),
            ("MaxStreamingBitrate", String(AirPlayStream.maxBitrate)),
            ("VideoBitrate", String(AirPlayStream.maxBitrate - AirPlayStream.audioBitrate)),
            ("AudioBitrate", String(AirPlayStream.audioBitrate)),
            ("TranscodingMaxAudioChannels", String(AirPlayStream.maxAudioChannels)),
            ("MaxWidth", String(AirPlayStream.maxWidth)),
            ("MaxHeight", String(AirPlayStream.maxHeight)),
            ("AllowVideoStreamCopy", "true"),
            ("AllowAudioStreamCopy", "true"),
            ("BreakOnNonKeyFrames", "true"),
        ]
        return client.url(with: Request<Data>(path: "/Videos/\(itemID)/master.m3u8", query: query), queryAPIKey: true)
    }

    /// The address of the server's converted version of a film as one file
    /// (`/Videos/<item>/stream.<container>`), made while it is fetched, for
    /// downloading at a smaller size. `query` holds what to make; the
    /// device and the token are added here. It carries the token, so it
    /// must not be logged or shown.
    public func convertedStreamURL(itemID: String, container: String, query: [(String, String?)]) -> URL? {
        let query = query + [("DeviceId", remote.deviceID)]
        return client.url(with: Request<Data>(path: "/Videos/\(itemID)/stream.\(container)", query: query), queryAPIKey: true)
    }

    // MARK: Converted streams (HLS)

    /// The length of a segment of a converted stream the player plays, in
    /// seconds: short, so a seek or a change of level starts quickly.
    public static let segmentLength = 6

    /// The length of a segment of a converted download, in seconds. Longer
    /// than the player's, so a download is fewer requests: the system's
    /// background downloader starts each one, and wakes the app when they
    /// end. Jellyfin starts converting again at a segment asked for more
    /// than about 24 seconds past where it is, so a download asks for one
    /// at a time, in order (AGENTS.md, "Downloads").
    public static let downloadSegmentLength = 30

    /// The address of the server's converted version at a level, as HLS
    /// (`master.m3u8`): H.264 and AAC in fragmented MP4 segments of
    /// `segmentLength` seconds (the player's, unless given), within the
    /// level's bitrate and picture.
    /// Both the width and the height are given: the server leaves out a
    /// height alone when the picture is wider than it is tall.
    ///
    /// `audioStreamIndex` and `subtitleStreamIndex` are the source's
    /// stream indexes (`SourceStream.index`); the subtitles are drawn into
    /// the picture, since a converted stream carries none of its own.
    /// `playSessionID` ties the conversion to the playback reports and is
    /// what `stopConverting` stops. It carries the token, so it must not
    /// be logged or shown.
    ///
    /// Audio only (`conversion.isAudioOnly`) is the server's sound-only
    /// stream, `/Audio/<id>/main.m3u8` (its master playlist fails for a
    /// video), when no sound track is asked for or the one asked for is
    /// the server's own choice there (`SourceStream.serversOwnSound` of
    /// `streams`): that stream names no track to the converter. Any
    /// other track comes in the video's stream, with the conversion's
    /// tiny picture, since that is the only one that takes
    /// `AudioStreamIndex`. Subtitles are never drawn into it.
    public func hlsStreamURL(
        itemID: String, mediaSourceID: String?, conversion: StreamLevel.Conversion, playSessionID: String,
        audioStreamIndex: Int? = nil, subtitleStreamIndex: Int? = nil, segmentLength: Int = segmentLength,
        streams: [SourceStream]? = nil
    ) -> URL? {
        if conversion.isAudioOnly {
            let own = streams.flatMap { SourceStream.serversOwnSound(in: $0) }
            if audioStreamIndex == nil || (own != nil && own?.index == audioStreamIndex) {
                return soundOnlyStreamURL(itemID: itemID, mediaSourceID: mediaSourceID, conversion: conversion, playSessionID: playSessionID, segmentLength: segmentLength)
            }
        }
        var query: [(String, String?)] = [
            ("MediaSourceId", mediaSourceID ?? itemID),
            ("DeviceId", remote.deviceID),
            ("PlaySessionId", playSessionID),
            ("VideoCodec", "h264"),
            ("AudioCodec", "aac"),
            ("SegmentContainer", "mp4"),
            ("SegmentLength", String(segmentLength)),
            ("MinSegments", "1"),
            ("MaxStreamingBitrate", String(conversion.bitrate)),
            ("VideoBitrate", String(conversion.videoBitrate)),
            ("AudioBitrate", String(conversion.audioBitrate)),
            ("TranscodingMaxAudioChannels", String(conversion.audioChannels)),
            ("MaxWidth", String(conversion.maxWidth)),
            ("MaxHeight", String(conversion.maxHeight)),
            ("AllowVideoStreamCopy", "false"),
            ("AllowAudioStreamCopy", "false"),
            ("BreakOnNonKeyFrames", "false"),
        ]
        if let audioStreamIndex { query.append(("AudioStreamIndex", String(audioStreamIndex))) }
        if let subtitleStreamIndex, !conversion.isAudioOnly {
            query.append(("SubtitleStreamIndex", String(subtitleStreamIndex)))
            query.append(("SubtitleMethod", "Encode"))
        }
        return client.url(with: Request<Data>(path: "/Videos/\(itemID)/master.m3u8", query: query), queryAPIKey: true)
    }

    /// The server's sound alone, as a media playlist of AAC in fragmented
    /// MP4: the converter is given no picture and no track (`-vn`).
    private func soundOnlyStreamURL(
        itemID: String, mediaSourceID: String?, conversion: StreamLevel.Conversion, playSessionID: String, segmentLength: Int
    ) -> URL? {
        let query: [(String, String?)] = [
            ("MediaSourceId", mediaSourceID ?? itemID),
            ("DeviceId", remote.deviceID),
            ("PlaySessionId", playSessionID),
            ("AudioCodec", "aac"),
            ("SegmentContainer", "mp4"),
            ("SegmentLength", String(segmentLength)),
            ("MinSegments", "1"),
            ("MaxStreamingBitrate", String(conversion.audioBitrate)),
            ("AudioBitrate", String(conversion.audioBitrate)),
            ("AudioChannels", String(conversion.audioChannels)),
            ("TranscodingMaxAudioChannels", String(conversion.audioChannels)),
            ("AllowAudioStreamCopy", "false"),
            ("BreakOnNonKeyFrames", "false"),
        ]
        return client.url(with: Request<Data>(path: "/Audio/\(itemID)/main.m3u8", query: query), queryAPIKey: true)
    }

    /// Fetches a converted stream's playlist, or anything else at an
    /// address of this server's: the master playlist's address, or one a
    /// playlist gave. Refuses an address on another host, so the token
    /// in it goes nowhere else.
    public func fetch(_ url: URL, timeout: Duration = defaultTimeout) async throws -> Data {
        guard let base = address.url, url.host() == base.host(), url.port == base.port, url.scheme == base.scheme else {
            throw RemoteError.invalidAddress
        }
        return try await Self.mappingErrors {
            var request = URLRequest(url: url)
            request.timeoutInterval = timeout.seconds
            let session = URLSession(configuration: Self.sessionConfiguration())
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ..< 300).contains(status) else {
                throw status == 401 ? RemoteError.unauthorized : RemoteError.server(status: status)
            }
            return data
        }
    }

    /// A converted stream's segments: the master playlist at `url` is read,
    /// then the one variant it lists. A media playlist at `url` (audio
    /// only's) is read as it is.
    public func hlsSegments(at url: URL, timeout: Duration = defaultTimeout) async throws -> HLSMediaPlaylist {
        let master = try await fetch(url, timeout: timeout)
        if let playlist = HLSMediaPlaylist(String(decoding: master, as: UTF8.self), relativeTo: url) {
            return playlist
        }
        guard let variant = HLSMediaPlaylist.variant(inMaster: String(decoding: master, as: UTF8.self), relativeTo: url) else {
            throw RemoteError.invalidResponse("no variant in the playlist")
        }
        let media = try await fetch(variant, timeout: timeout)
        guard let playlist = HLSMediaPlaylist(String(decoding: media, as: UTF8.self), relativeTo: variant) else {
            throw RemoteError.invalidResponse("an unreadable playlist")
        }
        return playlist
    }

    /// Stops the server's conversion for a playback, once it ends or moves
    /// to another level, so the server stops working on it at once.
    public func stopConverting(playSessionID: String, timeout: Duration = .seconds(5)) async throws {
        let request = Request<Void>(
            path: "/Videos/ActiveEncodings", method: "DELETE",
            query: [("DeviceId", remote.deviceID), ("PlaySessionId", playSessionID)]
        )
        try await send(request, timeout: timeout)
    }

    /// The sound and subtitle streams of a copy's file, as the server read
    /// them: what a converted stream can be asked to carry.
    public func sourceStreams(itemID: String, mediaSourceID: String?, timeout: Duration = defaultTimeout) async throws -> [SourceStream] {
        struct Info: Decodable {
            struct Source: Decodable {
                let Id: String?
                let MediaStreams: [SourceStream]?
            }

            let MediaSources: [Source]?
        }
        let request = Request<Data>(path: "/Items/\(itemID)/PlaybackInfo", query: [("UserId", remote.userID)])
        let info: Info = try await decoded(for: request, timeout: timeout)
        let sources = info.MediaSources ?? []
        let source = sources.first { $0.Id == (mediaSourceID ?? itemID) } ?? sources.first
        return (source?.MediaStreams ?? []).filter { $0.kind == .audio || $0.kind == .subtitle }
    }

    /// The address of one subtitle stream of a copy as a file of its own,
    /// in `format` ("srt", "ass"): an external file as the server keeps it,
    /// or one taken out of the video, which the server does the first time
    /// it is asked. Text subtitles only. It carries the token, so it must
    /// not be logged or shown.
    public func subtitleURL(itemID: String, mediaSourceID: String?, streamIndex: Int, format: String) -> URL? {
        let path = "/Videos/\(itemID)/\(mediaSourceID ?? itemID)/Subtitles/\(streamIndex)/Stream.\(format)"
        return client.url(with: Request<Data>(path: path), queryAPIKey: true)
    }

    // MARK: Errors

    private static func decoded<T: Decodable>(
        _ client: JellyfinClient,
        _ request: Request<some Any>,
        timeout: Duration
    ) async throws -> T {
        let data = try await mappingErrors {
            try await client.data(for: request) { $0.timeoutInterval = timeout.seconds }.value
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw RemoteError.invalidResponse("\(error)")
        }
    }

    private static let untrustedCertificateCodes: Set<URLError.Code> = [
        .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
        .serverCertificateNotYetValid, .clientCertificateRequired, .clientCertificateRejected,
    ]

    /// An answer that broke off or could not be read, as a port of the
    /// other scheme gives.
    private static let droppedAnswerCodes: Set<URLError.Code> = [
        .networkConnectionLost, .badServerResponse, .cannotParseResponse, .zeroByteResource,
    ]

    private static func mappingErrors<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as APIError {
            switch error {
            case .unacceptableStatusCode(401):
                throw RemoteError.unauthorized
            case let .unacceptableStatusCode(status):
                throw RemoteError.server(status: status)
            }
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where untrustedCertificateCodes.contains(error.code) {
            throw RemoteError.untrustedCertificate
        } catch let error as URLError where error.code == .secureConnectionFailed {
            throw RemoteError.secureConnectionFailed
        } catch let error as URLError where error.code == .appTransportSecurityRequiresSecureConnection {
            throw RemoteError.needsHTTPS
        } catch let error as URLError where droppedAnswerCodes.contains(error.code) {
            throw RemoteError.invalidResponse("no readable answer (\(error.code.rawValue))")
        } catch let error as CancellationError {
            throw error
        } catch let error as RemoteError {
            throw error
        } catch {
            throw RemoteError.unreachable(error.localizedDescription)
        }
    }
}

extension Duration {
    /// The duration in seconds, with its fraction.
    public var seconds: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}

extension RemoteError {
    /// True for a failure that a port answering to the other scheme gives:
    /// a broken secure connection, a dropped or unreadable answer, or a
    /// "bad request" from a server that got plain http on its https port.
    var mayBeWrongScheme: Bool {
        switch self {
        case .secureConnectionFailed, .invalidResponse, .server(status: 400): true
        default: false
        }
    }

    /// What the failure says about the address, when asking who the server
    /// is: an answer that is not Jellyfin's is not a server problem.
    var asServerInfoProblem: RemoteError {
        switch self {
        case .invalidResponse, .server(status: 404), .server(status: 400): .notJellyfin
        default: self
        }
    }
}
