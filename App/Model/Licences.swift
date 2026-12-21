// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import PlayerKit

/// The licences of the app and of every library built into it, as written
/// by `scripts/update-licences` into the app's `Licences` folder.
struct LicenceList: Decodable {
    /// One licence text, kept as a file of its own because several
    /// libraries share the longer ones.
    struct Text: Decodable, Hashable {
        let title: String
        let file: String

        /// The text itself, or a line saying it is missing.
        var body: String {
            guard let url = LicenceList.folder?.appending(path: "texts").appending(path: file),
                  let text = try? String(contentsOf: url, encoding: .utf8)
            else { return "This licence text is missing from the app." }
            return text
        }
    }

    struct Library: Decodable, Hashable, Identifiable {
        let id: String
        let name: String
        let version: String
        /// The licence's short name, such as `LGPL-3.0-or-later`.
        let licence: String
        /// The playback engine this library belongs to, when it is one's.
        let engine: String?
        /// The platforms it is built into, when not all of them.
        let platforms: [String]?
        let homepage: URL
        /// Where the source of exactly this version is.
        let source: URL
        /// The scripts that built the binary in the app, for prebuilt ones.
        let build: URL?
        let note: String?
        let texts: [Text]
    }

    struct App: Decodable {
        let licence: String
        let source: URL
        let texts: [Text]
    }

    let app: App
    let components: [Library]

    /// The list in this copy of the app. Nil only if the app was put
    /// together without its `Licences` folder.
    static let bundled: LicenceList? = {
        guard let url = folder?.appending(path: "licences.json"), let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(LicenceList.self, from: data)
    }()

    private static var folder: URL? {
        Bundle.main.resourceURL?.appending(path: "Licences", directoryHint: .isDirectory)
    }

    /// The libraries that are in this build: an engine that was left out
    /// leaves its libraries out, and so does a platform a library is not
    /// built for.
    func libraries(ofEngine engine: PlayerEngine?) -> [Library] {
        #if os(macOS)
        let platform = "macOS"
        #elseif os(tvOS)
        let platform = "tvOS"
        #else
        let platform = "iOS"
        #endif
        return components.filter { library in
            library.engine == engine?.rawValue && (library.platforms?.contains(platform) ?? true)
        }
    }
}

/// The app's own version, as the person would quote it: "0.8.3 (build 42)".
/// The build number is Xcode Cloud's (CFBundleVersion); a local build shows
/// whatever project.yml has. Send Feedback sends both already
/// (`OrfisAppVersion`).
enum AppVersion {
    static var text: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        guard let build = info["CFBundleVersion"] as? String, !build.isEmpty else { return version }
        return "\(version) (build \(build))"
    }
}
