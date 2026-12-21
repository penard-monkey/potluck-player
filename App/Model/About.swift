// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation
import PlayerKit
import HealthChecks
import Remotes

/// The projects About & Licences thanks, from the app's
/// `Acknowledgements.json`, which both the TV and the other platforms read.
/// `scripts/update-licences --check` keeps it in step with the list of
/// libraries.
struct Acknowledgements: Decodable {
    struct Project: Decodable, Identifiable {
        let name: String
        let line: String
        let url: URL
        var id: String { name }
    }

    let projects: [Project]

    static let bundled: [Project] = {
        guard let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode(Acknowledgements.self, from: data)
        else { return [] }
        return list.projects
    }()
}

/// The playback engine films play on, and its version from the list of
/// libraries: "mpv 0.41.0 · FFmpeg 9.0.2".
@MainActor
enum EngineInUse {
    /// The engine `Engine.makePlayer()` picks first.
    static var engine: PlayerEngine? {
        let current = EngineSetting.current
        return Engine.available.contains(current) ? current : Engine.available.first
    }

    static var text: String {
        guard let engine else { return "None in this build" }
        let libraries = LicenceList.bundled?.libraries(ofEngine: engine) ?? []
        let versions = versionIDs(of: engine).compactMap { id in
            libraries.first { $0.id == id }.map { "\($0.name) \($0.version)" }
        }
        return versions.isEmpty ? engine.displayName : versions.joined(separator: " · ")
    }

    /// The libraries whose versions say which engine this is.
    private static func versionIDs(of engine: PlayerEngine) -> [String] {
        switch engine {
        case .mpv: ["mpv-libmpv", "mpv-ffmpeg"]
        case .vlc: ["vlckit-spm"]
        }
    }
}

/// What About & Licences says of a server's Jellyfin.
enum JellyfinVersion: Equatable {
    case version(String)
    /// It answered without saying.
    case notSaid
    /// It did not answer the question, or another server did.
    case noAnswer
}

extension AppModel {
    /// The Jellyfin version of every server that answers now, asked at
    /// once, with no token. The others are left out: their health says why.
    func jellyfinVersions() async -> [RemoteID: JellyfinVersion] {
        let ids = remotes.map(\.id).filter { health(of: $0).isOnline }
        let store = store
        return await withTaskGroup(of: (RemoteID, JellyfinVersion).self) { group in
            for id in ids {
                group.addTask {
                    do {
                        return (id, try await store.jellyfinVersion(of: id).map(JellyfinVersion.version) ?? .notSaid)
                    } catch {
                        return (id, .noAnswer)
                    }
                }
            }
            var versions: [RemoteID: JellyfinVersion] = [:]
            for await (id, version) in group { versions[id] = version }
            return versions
        }
    }
}

extension JellyfinVersion? {
    /// The line for a server in About & Licences: its Jellyfin version when
    /// it answers, else why there is none.
    func text(health: RemoteHealth) -> String {
        switch health {
        case .online:
            switch self {
            case let .version(version)?: "Jellyfin \(version)"
            case .notSaid?: "Jellyfin, version not said"
            case .noAnswer?: "Did not say its version"
            case nil: "Asking…"
            }
        case .unknown: "Checking…"
        case .reconnecting: "Reconnecting…"
        case .offline: "Offline"
        case .needsSignIn: "Needs sign-in"
        }
    }
}
