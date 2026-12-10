// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Get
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
        guard let url = address.url else { throw RemoteError.invalidAddress }
        self.remote = credential.remote
        self.address = address
        self.client = JellyfinClient(
            configuration: .init(
                url: url,
                accessToken: credential.token,
                client: identity.name,
                deviceName: identity.deviceName,
                deviceID: credential.remote.deviceID,
                version: identity.version
            ),
            sessionConfiguration: .ephemeral
        )
    }

    // MARK: Signing in and out

    /// The server's own ID and name, as it reports them to anyone.
    public struct ServerInfo: Decodable, Sendable, Hashable {
        public let Id: String
        public let ServerName: String?
    }

    /// Asks the server at an address who it is. Needs no token.
    public static func serverInfo(
        at address: RemoteAddress,
        identity: ClientIdentity,
        timeout: Duration = defaultTimeout
    ) async throws -> ServerInfo {
        guard let url = address.url else { throw RemoteError.invalidAddress }
        let client = JellyfinClient(
            configuration: .init(
                url: url,
                client: identity.name,
                deviceName: identity.deviceName,
                deviceID: UUID().uuidString,
                version: identity.version
            ),
            sessionConfiguration: .ephemeral
        )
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
        guard let url = address.url else { throw RemoteError.invalidAddress }
        let server = try await serverInfo(at: address, identity: identity, timeout: timeout)
        let deviceID = deviceIDs[server.Id] ?? UUID().uuidString
        let client = JellyfinClient(
            configuration: .init(
                url: url,
                client: identity.name,
                deviceName: identity.deviceName,
                deviceID: deviceID,
                version: identity.version
            ),
            sessionConfiguration: .ephemeral
        )

        struct Authentication: Decodable {
            struct User: Decodable {
                let Id: String
                let Name: String?
            }

            let AccessToken: String
            let User: User
        }

        let authentication: Authentication = try await decoded(
            client,
            Paths.authenticateUserByName(.init(pw: password, username: username)),
            timeout: timeout
        )

        let remote = Remote(
            address: address,
            serverID: server.Id,
            serverName: server.ServerName ?? address.description,
            userID: authentication.User.Id,
            username: authentication.User.Name ?? username,
            deviceID: deviceID
        )
        return Credential(remote: remote, token: authentication.AccessToken)
    }

    /// Ends the session on the server, which revokes the token.
    public func signOut(timeout: Duration = defaultTimeout) async throws {
        try await send(Paths.reportSessionEnded, timeout: timeout)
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
