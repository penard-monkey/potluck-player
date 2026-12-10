// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import Remotes
import Testing

/// Reading an address as a person types or pastes it, and the form's
/// fields. Placeholder names only.
@Suite struct AddressEntryTests {
    typealias Parsed = RemoteAddress.Parsed

    @Test(arguments: [
        ("https://jellyfin.example.com", Parsed(scheme: .https, host: "jellyfin.example.com")),
        ("http://mac-mini:8096", Parsed(scheme: .http, host: "mac-mini", port: 8096)),
        ("mac-mini.local:8096/jellyfin", Parsed(host: "mac-mini.local", port: 8096, path: "/jellyfin")),
        ("[fd7a::1]:8096", Parsed(host: "[fd7a::1]", port: 8096)),
        ("fd7a::1", Parsed(host: "[fd7a::1]")),
        ("http://[FE80::1%en0]:8096/", Parsed(scheme: .http, host: "[fe80::1%en0]", port: 8096)),
        ("HTTPS://Jellyfin.Example.COM/", Parsed(scheme: .https, host: "jellyfin.example.com")),
        ("HttP://192.168.1.20:8096", Parsed(scheme: .http, host: "192.168.1.20", port: 8096)),
        ("https://example.com/jellyfin///", Parsed(scheme: .https, host: "example.com", path: "/jellyfin")),
        ("https://example.com/jellyfin/web/#/home.html", Parsed(scheme: .https, host: "example.com", path: "/jellyfin")),
        ("http://192.168.1.20:8096/web/index.html", Parsed(scheme: .http, host: "192.168.1.20", port: 8096)),
        ("https://example.com/?x=1", Parsed(scheme: .https, host: "example.com")),
        ("  192.168.1.20 \n", Parsed(host: "192.168.1.20")),
        ("nas.tail1234.ts.net", Parsed(host: "nas.tail1234.ts.net")),
        ("media_box", Parsed(host: "media_box")),
    ])
    func addressesAreSplitIntoTheirParts(_ text: String, _ expected: Parsed) {
        #expect(RemoteAddress.parse(text) == expected)
    }

    @Test(arguments: [
        "", "   ", "ftp://example.com", "http://", "https:///jellyfin", "host:abc", "host:70000", "host:0", "host:",
        "my server", "user@host", "http://user:pw@host", "[fd7a::1", "[not-an-ip]:80", "http://:8096", "a..b",
        ".example.com", "jelly fin.local", "exämple.com", "fd7a:::zz",
    ])
    func junkIsNotAnAddress(_ text: String) {
        #expect(RemoteAddress.parse(text) == nil)
    }

    // MARK: The form

    @Test func thePortFollowsTheSchemeUntilItIsChanged() {
        var entry = AddressEntry()
        #expect(entry.port == "8096")
        entry.scheme = .https
        #expect(entry.port == "443")
        entry.editPort("8920")
        entry.scheme = .http
        #expect(entry.port == "8920")
    }

    @Test func aPastedURLIsUnderstoodAtOnceAndSplitIntoTheFields() {
        var entry = AddressEntry()
        entry.host = "https://jellyfin.example.com/jellyfin/"
        // Before splitting, the host field's own scheme already wins.
        #expect(entry.address == RemoteAddress(scheme: .https, host: "jellyfin.example.com", port: 443, path: "/jellyfin"))
        entry.split()
        #expect(entry.scheme == .https)
        #expect(entry.host == "jellyfin.example.com")
        #expect(entry.port == "443")
        #expect(entry.path == "/jellyfin")
        #expect(entry.address == RemoteAddress(scheme: .https, host: "jellyfin.example.com", port: 443, path: "/jellyfin"))
    }

    @Test func aPastedPortIsKept() {
        var entry = AddressEntry()
        entry.host = "http://mac-mini:8097"
        entry.split()
        #expect(entry.host == "mac-mini" && entry.port == "8097" && entry.portEdited)
        // Changing the scheme now leaves the port alone.
        entry.scheme = .https
        #expect(entry.address == RemoteAddress(scheme: .https, host: "mac-mini", port: 8097))
    }

    @Test func aBareHostKeepsTheChosenScheme() {
        var entry = AddressEntry()
        entry.scheme = .https
        entry.host = "jellyfin.example.com"
        entry.split()
        #expect(entry.scheme == .https)
        #expect(entry.address == RemoteAddress(scheme: .https, host: "jellyfin.example.com", port: 443))
    }

    @Test func plainHTTPToTheInternetIsRefusedBeforeAnythingIsSent() {
        var entry = AddressEntry()
        entry.host = "jellyfin.example.com"
        #expect(entry.problem == .needsHTTPS)
        #expect(entry.address == nil)
        entry.scheme = .https
        #expect(entry.problem == nil)
    }

    @Test func emptyOrBadFieldsSayWhy() {
        var entry = AddressEntry()
        #expect(entry.problem == .empty)
        entry.host = "my server"
        #expect(entry.problem == .invalidHost)
        entry.host = "media.local"
        entry.editPort("99999")
        #expect(entry.problem == .invalidPort)
    }

    @Test func signingInAgainStartsFromTheAddress() {
        let address = RemoteAddress(scheme: .https, host: "a.example.com", port: 443, path: "/jf")
        let entry = AddressEntry(address)
        #expect(entry.address == address)
        #expect(!entry.portEdited)
        #expect(AddressEntry(RemoteAddress(host: "media.local", port: 8196)).portEdited)
    }

    @Test func aPasteIsSeveralCharactersAtOnce() {
        #expect(AddressEntry.isPaste(from: "", to: "https://example.com"))
        #expect(!AddressEntry.isPaste(from: "exampl", to: "example"))
    }
}
