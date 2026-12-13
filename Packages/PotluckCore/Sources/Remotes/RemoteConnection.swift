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
