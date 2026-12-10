// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
@testable import Remotes
import Synchronization

/// Answers the app's requests to made-up hosts (`<name>.stub.local`) in
/// place of a Jellyfin server, and records them. Each test uses hosts of its
/// own, so tests running side by side do not meet. Requests to any other
/// host go out as usual.
final class StubServer: Sendable {
    /// What a request gets: a status and a body, or a failure.
    enum Answer: Sendable {
        case json(Int, String)
        case failure(URLError.Code)

        static func ok(_ json: String) -> Answer { .json(200, json) }
    }

    struct Recorded: Sendable {
        let method: String
        let url: URL
        let authorization: String
        let body: Data
    }

    /// Answers by scheme and port, then path ("http:8096/System/Info/Public").
    private let handler: @Sendable (_ key: String, _ request: Recorded) -> Answer
    private let requests = Mutex<[Recorded]>([])
    let host: String

    init(_ name: String, handler: @escaping @Sendable (_ key: String, _ request: Recorded) -> Answer) {
        self.host = "\(name).stub.local"
        self.handler = handler
        StubProtocol.register(self)
    }

    var recorded: [Recorded] { requests.withLock { $0 } }

    func address(_ scheme: RemoteAddress.Scheme = .http, port: Int? = nil, path: String = "") -> RemoteAddress {
        RemoteAddress(scheme: scheme, host: host, port: port ?? scheme.defaultPort, path: path)
    }

    fileprivate func answer(_ request: Recorded) -> Answer {
        requests.withLock { $0.append(request) }
        let key = "\(request.url.scheme ?? ""):\(request.url.port ?? 0)\(request.url.path())"
        return handler(key, request)
    }

    static let serverInfo = #"{"Id":"stub-server","ServerName":"Stub"}"#
}

final class StubProtocol: URLProtocol, @unchecked Sendable {
    private static let servers = Mutex<[String: StubServer]>([:])

    static func register(_ server: StubServer) {
        servers.withLock { $0[server.host] = server }
        RemoteConnection.testProtocols.withLock { protocols in
            if !protocols.contains(where: { $0 == StubProtocol.self }) { protocols.append(StubProtocol.self) }
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host()?.hasSuffix(".stub.local") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host(),
              let server = Self.servers.withLock({ $0[host] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let recorded = StubServer.Recorded(
            method: request.httpMethod ?? "GET",
            url: url,
            authorization: request.value(forHTTPHeaderField: "Authorization") ?? "",
            body: request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        )
        switch server.answer(recorded) {
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case let .json(status, body):
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
