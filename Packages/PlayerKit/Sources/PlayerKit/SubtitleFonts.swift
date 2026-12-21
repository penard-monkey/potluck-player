// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CoreText
import Foundation

/// Fonts the app carries for subtitles, in the app's `SubtitleFonts`
/// folder. Both engines draw text subtitles with FreeType, from font files:
/// on the iPad, iPhone and Apple TV the only system font with Chinese in
/// full (PingFang) cannot be opened that way, and Chinese came out as
/// boxes. mpv is given the folder (`sub-fonts-dir`); VLC finds them
/// through CoreText once they are registered for the app.
public enum SubtitleFonts {
    /// The folder, when the app has one.
    public static let folder: URL? = Bundle.main.url(forResource: "SubtitleFonts", withExtension: nil)

    /// mpv's own default font for subtitles.
    static let mpvDefault = "sans-serif"

    /// The family of a font the app carries for subtitles in this language,
    /// when it has one: Chinese only. Other text keeps the system's fonts.
    public static func family(for tag: String?) -> String? {
        guard folder != nil, let tag, TrackLanguage.code(tag) == "zh" else { return nil }
        return "Noto Sans SC"
    }

    /// The family VLC draws every text subtitle with, when the app carries
    /// one.
    public static var vlcFamily: String? {
        folder == nil ? nil : "Noto Sans SC"
    }

    /// Registers the fonts with CoreText for this process. Safe to call
    /// more than once.
    public static func register() {
        _ = registered
    }

    private static let registered: Bool = {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return false }
        let fonts = files.filter { ["otf", "ttf", "ttc"].contains($0.pathExtension.lowercased()) }
        for font in fonts {
            CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
        }
        return !fonts.isEmpty
    }()
}
