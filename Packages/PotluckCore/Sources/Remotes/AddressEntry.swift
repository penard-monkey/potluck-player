// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

extension RemoteAddress {
    /// What a person typed or pasted as a server's address, split into its
    /// parts. Only what the text says is set: a scheme or a port it does not
    /// give is nil, for the form to fill in.
    public struct Parsed: Hashable, Sendable {
        public var scheme: Scheme?
        /// Lowercased. An IPv6 address is in brackets (`[fd7a::1]`).
        public var host: String
        public var port: Int?
        /// Empty, or `/jellyfin` with no slash at the end.
        public var path: String

        public init(scheme: Scheme? = nil, host: String, port: Int? = nil, path: String = "") {
            self.scheme = scheme
            self.host = host
            self.port = port
            self.path = RemoteAddress(host: host, port: 1, path: path).path
        }

        /// True when the text held more than a host: a scheme, a port or a
        /// path, for the form to move into their own fields.
        public var hasMoreThanHost: Bool {
            scheme != nil || port != nil || !path.isEmpty
        }
    }

    /// Reads an address as a person types or pastes it: a bare host
    /// (`192.168.1.20`, `mac-mini.local`, `fd7a::1`), with a port
    /// (`mac-mini:8096`, `[fd7a::1]:8096`), with a path
    /// (`mac-mini.local:8096/jellyfin`), or a whole URL
    /// (`https://jellyfin.example.com/`). Nil for anything that is not one:
    /// another scheme, a bad port, a host with spaces or other characters no
    /// host name has.
    ///
    /// A query, a fragment, or a page of the web interface pasted from a
    /// browser (`/web/#/home.html`) is dropped: the server is what is
    /// before it.
    public static func parse(_ text: String) -> Parsed? {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return nil }

        var scheme: Scheme?
        if let range = rest.range(of: "://") {
            guard let given = Scheme(rawValue: rest[..<range.lowerBound].lowercased()) else { return nil }
            scheme = given
            rest = String(rest[range.upperBound...])
        }
        // A query or fragment is not part of where the server is.
        if let cut = rest.firstIndex(where: { $0 == "?" || $0 == "#" }) { rest = String(rest[..<cut]) }

        let authority: Substring
        var path = ""
        if let slash = rest.firstIndex(of: "/") {
            authority = rest[..<slash]
            path = String(rest[slash...])
        } else {
            authority = rest[...]
        }
        // The web interface's own page, pasted from a browser's address bar.
        if let web = path.range(of: "/web", options: .backwards) {
            let after = path[web.upperBound...]
            if after.isEmpty || after.hasPrefix("/") { path = String(path[..<web.lowerBound]) }
        }
        guard !authority.contains("@") else { return nil }

        var host: String
        var port: Int?
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = String(authority[authority.index(after: authority.startIndex) ..< close])
            let after = authority[authority.index(after: close)...]
            if !after.isEmpty {
                guard after.hasPrefix(":"), let number = portNumber(after.dropFirst()) else { return nil }
                port = number
            }
            guard ipv6Words(host.lowercased()) != nil else { return nil }
        } else if authority.filter({ $0 == ":" }).count > 1 {
            // A bare IPv6 address, which cannot have a port without brackets.
            host = String(authority)
            guard ipv6Words(host.lowercased()) != nil else { return nil }
        } else if let colon = authority.firstIndex(of: ":") {
            host = String(authority[..<colon])
            guard let number = portNumber(authority[authority.index(after: colon)...]) else { return nil }
            port = number
        } else {
            host = String(authority)
        }

        host = host.lowercased()
        if host.contains(":") {
            host = "[\(host)]"
        } else {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
            guard !host.isEmpty, host.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }),
                  !host.hasPrefix("."), !host.contains("..")
            else { return nil }
        }
        return Parsed(scheme: scheme, host: host, port: port, path: path)
    }

    private static func portNumber(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.count <= 5, text.allSatisfy(\.isASCII), let number = Int(text),
              (1 ... 65535).contains(number)
        else { return nil }
        return number
    }
}

/// The address part of a sign-in form: a scheme, a host, a port and a path,
/// as the person fills them in, and the address they make.
///
/// The host field takes a whole address too. What it holds beyond a host (a
/// scheme, a port, a path) wins over the other fields, so the address is
/// right as soon as it is pasted, and `split()` moves those parts into their
/// own fields for the person to see. The port follows the scheme (8096 for
/// http, 443 for https) until the person changes it.
public struct AddressEntry: Hashable, Sendable {
    public var scheme: RemoteAddress.Scheme = .http {
        didSet { if !portEdited { port = String(scheme.defaultPort) } }
    }

    public var host = ""
    /// Set it through `editPort(_:)`, so the port stops following the scheme.
    public private(set) var port = String(RemoteAddress.Scheme.http.defaultPort)
    public var path = ""
    /// True once the person typed a port, or one came with a pasted address.
    public private(set) var portEdited = false

    public init() {}

    /// The form for an address the remote has, to sign in again there.
    public init(_ address: RemoteAddress) {
        scheme = address.scheme
        host = address.host
        port = String(address.port)
        path = address.path
        portEdited = address.port != address.scheme.defaultPort
    }

    /// The port as the person typed it.
    public mutating func editPort(_ text: String) {
        port = text
        portEdited = true
    }

    /// Why the fields do not make an address yet. `.needsHTTPS` is an
    /// address the form must not send: plain http to the internet.
    public enum Problem: Hashable, Sendable {
        /// Nothing in the host field yet.
        case empty
        /// The host field holds something that is not an address.
        case invalidHost
        /// The port is not a number from 1 to 65535.
        case invalidPort
        /// Plain http to an address on the internet.
        case needsHTTPS
    }

    /// The address the fields make, or why they do not make one.
    public var result: Result<RemoteAddress, ProblemError> {
        let text = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(ProblemError(problem: .empty)) }
        guard let parsed = RemoteAddress.parse(text) else { return .failure(ProblemError(problem: .invalidHost)) }
        let scheme = parsed.scheme ?? scheme
        let portNumber: Int?
        if let given = parsed.port {
            portNumber = given
        } else if parsed.scheme != nil, parsed.scheme != self.scheme, !portEdited {
            // A pasted scheme brings its own usual port with it.
            portNumber = scheme.defaultPort
        } else {
            portNumber = Int(port.trimmingCharacters(in: .whitespaces)).flatMap { (1 ... 65535).contains($0) ? $0 : nil }
        }
        guard let portNumber else { return .failure(ProblemError(problem: .invalidPort)) }
        let address = RemoteAddress(
            scheme: scheme, host: parsed.host, port: portNumber,
            path: parsed.path.isEmpty ? path : parsed.path
        )
        if address.needsHTTPS { return .failure(ProblemError(problem: .needsHTTPS)) }
        return .success(address)
    }

    public struct ProblemError: Error, Hashable, Sendable {
        public let problem: Problem
    }

    /// The address, or nil while the fields do not make one.
    public var address: RemoteAddress? {
        try? result.get()
    }

    public var problem: Problem? {
        if case let .failure(error) = result { return error.problem }
        return nil
    }

    /// Moves what the host field holds beyond a host into the scheme, port
    /// and path fields. Call it when an address is pasted, and when the
    /// person leaves the field or sends the form. A bare host keeps the
    /// scheme chosen.
    public mutating func split() {
        guard let parsed = RemoteAddress.parse(host), parsed.hasMoreThanHost || parsed.host != host else { return }
        if let given = parsed.scheme { scheme = given }
        if let given = parsed.port { editPort(String(given)) }
        if !parsed.path.isEmpty { path = parsed.path }
        host = parsed.host
    }

    /// True when a change to the host field put in more than one character
    /// at once, as a paste does: the moment to `split()`.
    public static func isPaste(from old: String, to new: String) -> Bool {
        new.count - old.count > 1
    }
}
