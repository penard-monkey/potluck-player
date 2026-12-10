// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CryptoKit
import Foundation
import SwiftUI

#if os(macOS)
import AppKit

typealias PlatformImage = NSImage
#else
import UIKit

typealias PlatformImage = UIImage
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

/// Loads posters from the servers holding a title and keeps them on the
/// device, so a title whose servers are all offline still has its poster.
@MainActor
final class PosterLoader {
    /// One place a poster can come from: a copy's own server.
    struct Source: Hashable, Sendable {
        let url: URL
        let isOnline: Bool
    }

    private let directory: URL
    private let session: URLSession
    private let memory = NSCache<NSString, PlatformImage>()

    init(directory: URL) {
        self.directory = directory
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration)
        memory.countLimit = 400
    }

    /// The poster from the first source that has one: saved ones first, then
    /// the online servers in the order given (nearest first).
    func poster(from sources: [Source]) async -> PlatformImage? {
        for source in sources {
            if let image = memory.object(forKey: Self.key(for: source.url)) { return image }
        }
        for source in sources {
            // Saved under the address it came from before posters were kept
            // whatever the address: read once, then saved under the new name.
            let legacy = file(named: source.url.absoluteString)
            for file in [file(for: source.url), legacy] {
                guard let data = await Self.read(file), let image = PlatformImage(data: data) else { continue }
                memory.setObject(image, forKey: Self.key(for: source.url))
                if file == legacy { await Self.write(data, to: self.file(for: source.url), in: directory) }
                return image
            }
        }
        for source in sources where source.isOnline {
            guard let (data, response) = try? await session.data(from: source.url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = PlatformImage(data: data)
            else { continue }
            memory.setObject(image, forKey: Self.key(for: source.url))
            await Self.write(data, to: file(for: source.url), in: directory)
            return image
        }
        return nil
    }

    /// A poster is kept by its path and query, not its host and port: a
    /// server reached at another address (at home, away) has the same
    /// posters. Item IDs are unique on a server and between servers.
    private static func key(for url: URL) -> NSString {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        return "\(components?.path ?? url.path)?\(components?.query ?? "")" as NSString
    }

    private func file(for url: URL) -> URL {
        file(named: Self.key(for: url) as String)
    }

    private func file(named name: String) -> URL {
        let digest = SHA256.hash(data: Data(name.utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: name, directoryHint: .notDirectory)
    }

    private nonisolated static func read(_ file: URL) async -> Data? {
        try? Data(contentsOf: file)
    }

    private nonisolated static func write(_ data: Data, to file: URL, in directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
