// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if DEBUG
import Foundation

/// A film on one of the dev servers (dev/README.md), with the two ways of
/// streaming it. For the player test screen only: the app's real catalog
/// comes from PotluckCore.
struct DevFilm: Identifiable, Hashable, Sendable {
    let server: String
    let id: String
    let name: String
    let container: String
    let video: String
    let audio: String
    let subtitles: [String]
    let length: Duration?
    /// The file as it is on the server.
    let direct: URL
    /// The server's converted version (H.264 and AAC over HLS).
    let converted: URL

    var summary: String {
        ([container, video, audio] + (subtitles.isEmpty ? [] : ["subs: " + subtitles.joined(separator: "+")]))
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

enum DevServers {
    static let hostKey = "debug.devServerHost"

    /// The dev servers' ports. 8096 is never used: a real server may be there.
    private static let ports = [("a", 8196), ("b", 8296)]

    // The throwaway accounts that dev/servers creates on the local dev
    // servers. Never a real server's login.
    private static let user = "viewer"
    private static let password = "potluck-dev"
    private static let client = #"MediaBrowser Client="Potluck Player", Device="debug", DeviceId="potluck-player-debug", Version="0""#

    static var host: String {
        UserDefaults.standard.string(forKey: hostKey) ?? "127.0.0.1"
    }

    /// Every film on the dev servers that answer. A server that is offline
    /// is left out, with a line in `problems`.
    static func films() async -> (films: [DevFilm], problems: [String]) {
        var films: [DevFilm] = []
        var problems: [String] = []
        for (server, port) in ports {
            do {
                films += try await self.films(server: server, base: URL(string: "http://\(host):\(port)")!)
            } catch {
                problems.append("Server \(server) (port \(port)): \(error.localizedDescription)")
            }
        }
        return (films.sorted { ($0.name, $0.server) < ($1.name, $1.server) }, problems)
    }

    private static func films(server: String, base: URL) async throws -> [DevFilm] {
        var signIn = URLRequest(url: base.appending(path: "Users/AuthenticateByName"))
        signIn.httpMethod = "POST"
        signIn.timeoutInterval = 5
        signIn.setValue(client, forHTTPHeaderField: "Authorization")
        signIn.setValue("application/json", forHTTPHeaderField: "Content-Type")
        signIn.httpBody = try JSONEncoder().encode(["Username": user, "Pw": password])
        let session = try await decode(Session.self, from: signIn)

        var list = URLRequest(url: base.appending(path: "Items").appending(queryItems: [
            URLQueryItem(name: "userId", value: session.User.Id),
            URLQueryItem(name: "IncludeItemTypes", value: "Movie"),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "Fields", value: "MediaSources"),
        ]))
        list.timeoutInterval = 10
        list.setValue(client + #", Token="\#(session.AccessToken)""#, forHTTPHeaderField: "Authorization")
        let items = try await decode(Items.self, from: list).Items

        return items.compactMap { item in
            guard let source = item.MediaSources?.first else { return nil }
            let streams = source.MediaStreams ?? []
            func codec(_ type: String) -> String {
                streams.first { $0.Type == type }.map { stream in
                    let range = stream.VideoRangeType.flatMap { $0 == "SDR" || $0 == "Unknown" ? nil : " \($0)" } ?? ""
                    return (stream.Codec ?? "?") + range
                } ?? ""
            }
            let video = base.appending(path: "Videos/\(item.Id)")
            let key = URLQueryItem(name: "ApiKey", value: session.AccessToken)
            let media = URLQueryItem(name: "MediaSourceId", value: source.Id)
            return DevFilm(
                server: server,
                id: "\(server)/\(item.Id)",
                name: item.Name,
                container: source.Container ?? "",
                video: codec("Video"),
                audio: codec("Audio"),
                subtitles: streams.filter { $0.Type == "Subtitle" }.map { $0.Codec ?? "?" },
                length: item.RunTimeTicks.map { .milliseconds($0 / 10000) },
                direct: video.appending(path: "stream").appending(queryItems: [
                    URLQueryItem(name: "static", value: "true"), media, key,
                ]),
                converted: video.appending(path: "main.m3u8").appending(queryItems: [
                    media, key,
                    URLQueryItem(name: "VideoCodec", value: "h264"),
                    URLQueryItem(name: "AudioCodec", value: "aac"),
                    URLQueryItem(name: "SegmentContainer", value: "ts"),
                    URLQueryItem(name: "VideoBitrate", value: "8000000"),
                    URLQueryItem(name: "AudioBitrate", value: "192000"),
                    URLQueryItem(name: "TranscodingMaxAudioChannels", value: "2"),
                    URLQueryItem(name: "PlaySessionId", value: UUID().uuidString),
                    URLQueryItem(name: "DeviceId", value: "potluck-player-debug"),
                ])
            )
        }
    }

    private static func decode<Value: Decodable>(_: Value.Type, from request: URLRequest) async throws -> Value {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(Value.self, from: data)
    }

    // Jellyfin's own field names.
    private struct Session: Decodable {
        struct User: Decodable { let Id: String }
        let AccessToken: String
        let User: User
    }

    private struct Items: Decodable {
        struct Item: Decodable {
            let Id: String
            let Name: String
            let RunTimeTicks: Int?
            let MediaSources: [Source]?
        }

        struct Source: Decodable {
            let Id: String
            let Container: String?
            let MediaStreams: [Stream]?
        }

        struct Stream: Decodable {
            let `Type`: String
            let Codec: String?
            let VideoRangeType: String?
        }

        let Items: [Item]
    }
}
#endif
