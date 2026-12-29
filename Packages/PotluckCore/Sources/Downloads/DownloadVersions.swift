// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import CatalogCache
import Foundation
import Merging
import Remotes

// A film or an episode may be downloaded more than once: at several sizes,
// or at one size with the sound in several languages. Each is a version,
// a download of its own with its own file and subtitles; what they share is
// the title, and with it the place in history.

extension Download {
    /// The size it is, or will be: the one asked for, or the original when
    /// the file is no larger. Two sizes that come out as the original are
    /// one version.
    public var effectiveQuality: DownloadQuality { resolvedQuality ?? quality }

    /// Whether it is the version `quality` and `sound` ask for. `quality` is
    /// what the size resolves to (`DownloadCopy.resolved`) when the file is
    /// known. The original keeps every sound track, so its sound is not
    /// asked about.
    public func isVersion(_ quality: DownloadQuality, sound: DownloadSound = .myLanguages) -> Bool {
        guard effectiveQuality == quality else { return false }
        if quality == .original || (self.sound ?? .myLanguages) == sound { return true }
        guard case let .language(tag) = sound, let soundLanguage else { return false }
        return SoundLanguage.same(tag, soundLanguage)
    }

    /// Whether asking for `new` asks for this one again: the version it is,
    /// or, while it is not known what `new` comes out as, the size this one
    /// was asked for at (1080p of a small file came out as the original).
    func answers(_ new: Download) -> Bool {
        let sound = new.sound ?? .myLanguages
        if isVersion(new.effectiveQuality, sound: sound) { return true }
        return new.resolvedQuality == nil && quality == new.quality && (self.sound ?? .myLanguages) == sound
    }

    /// Whether its file is what `quality` with the sound `language` kept
    /// (`soundLanguage`: nil for a file with one track) would give again.
    func isSameFile(as quality: DownloadQuality, soundLanguage language: String?) -> Bool {
        effectiveQuality == quality && (quality == .original || soundLanguage == language)
    }

    /// How much picture it has, by the number of lines its shape would have
    /// on a full screen: the file's, or the conversion's when that is less.
    /// An original from before the size was noted counts as the most.
    var pictureClass: Int { pictureClass(at: effectiveQuality) }

    /// The same, had its file been downloaded at `quality`.
    private func pictureClass(at quality: DownloadQuality) -> Int {
        func lines(_ width: Int, _ height: Int) -> Int {
            switch max(height, width * 9 / 16) {
            case 1600...: 2160
            case 1000...: 1080
            case 640...: 720
            default: 480
            }
        }
        let file = (sourceWidth != nil || sourceHeight != nil) ? lines(sourceWidth ?? 0, sourceHeight ?? 0) : 2160
        switch quality {
        case .audio: return 0
        case .original: return file
        case .p480: return min(file, 480)
        case .p720: return min(file, 720)
        case .p1080: return min(file, 1080)
        }
    }

    /// Whether it does for a playlist that keeps `quality` beside another
    /// size: sound alone is only met by sound alone, and a picture by one at
    /// least as good, never by sound alone.
    public func meets(_ quality: DownloadQuality) -> Bool {
        if quality == .audio || effectiveQuality == .audio { return quality == effectiveQuality }
        let (mine, wanted) = ([pictureClass, effectiveQuality.rank], [pictureClass(at: quality), quality.rank])
        return !mine.lexicographicallyPrecedes(wanted)
    }

    /// The place of its sound among `languages`, the person's: the lower
    /// the better. The original has every track.
    private func soundRank(in languages: [String]) -> Int {
        if effectiveQuality == .original { return 0 }
        let kept: String?
        if let soundLanguage {
            kept = soundLanguage
        } else if case let .language(tag) = sound {
            kept = tag
        } else {
            // Not said: chosen from the person's languages, or the only track.
            return languages.count
        }
        return languages.firstIndex { SoundLanguage.same($0, kept) } ?? languages.count + 1
    }

    /// Whether Play takes this version before `other`: the better picture,
    /// then the file as it is before a conversion of the same picture, the
    /// larger conversion, the sound in the earlier of the person's
    /// languages, and the newer. Sound alone comes after any picture.
    fileprivate func plays(before other: Download, languages: [String]) -> Bool {
        func key(_ download: Download) -> [Int] {
            [download.pictureClass, download.effectiveQuality.rank, -download.soundRank(in: languages)]
        }
        let (mine, theirs) = (key(self), key(other))
        if mine != theirs { return theirs.lexicographicallyPrecedes(mine) }
        let (finished, otherFinished) = (finishedAt ?? .distantPast, other.finishedAt ?? .distantPast)
        if finished != otherFinished { return finished > otherFinished }
        return id.uuidString < other.id.uuidString
    }
}

extension Sequence<Download> {
    /// Of one title's versions, the one Play plays: the best picture among
    /// the finished ones, the sound in the person's `languages` (tags, the
    /// first wanted most) settling a tie, and Audio Only only when it is all
    /// there is. Nil when none is finished.
    public func versionToPlay(languages: [String] = []) -> Download? {
        filter(\.isDone).min { $0.plays(before: $1, languages: languages) }
    }

    /// One title's versions as a screen lists them: the best first, finished
    /// or not.
    public func versionsInOrder(languages: [String] = []) -> [Download] {
        sorted { $0.plays(before: $1, languages: languages) }
    }
}

/// Languages compared as a server ("spa") and the person's settings ("es",
/// "es-419") write them.
enum SoundLanguage {
    /// The same language, and the same region and script where both say one.
    static func same(_ a: String, _ b: String?) -> Bool {
        guard let b else { return false }
        let (x, y) = (Locale.Language(identifier: a), Locale.Language(identifier: b))
        guard let code = x.languageCode?.identifier(.alpha2) ?? x.languageCode?.identifier,
              code == y.languageCode?.identifier(.alpha2) ?? y.languageCode?.identifier
        else { return false }
        func agree(_ a: String?, _ b: String?) -> Bool { a == nil || b == nil || a == b }
        // As written: a script worked out from the language says nothing.
        return agree(region(a), region(b)) && agree(script(a), script(b))
    }

    private static func region(_ tag: String) -> String? {
        Locale.Components(identifier: tag).languageComponents.region?.identifier
    }

    private static func script(_ tag: String) -> String? {
        Locale.Components(identifier: tag).languageComponents.script?.identifier
    }
}

// MARK: - Asking for several titles

/// Which titles of a batch are asked for when some are already here at
/// another size or with other sound.
public enum DownloadScope: Sendable, Hashable {
    /// Those with no version at all: a title that has any counts as
    /// downloaded, so nothing is kept twice by surprise.
    case missing
    /// Those with no version that does for the size (`Download.meets`): what
    /// a playlist kept at two sizes asks for, so that the sound alone does
    /// not pass for the picture, nor the smaller picture for the larger.
    case missingSize
    /// Every title that lacks the version asked for.
    case everyTitle
}

/// What is on the device or planned already, while a batch is worked out.
struct DownloadsThere {
    private let existing: [Download]
    private let scope: DownloadScope
    private let sound: DownloadSound
    private var planned: Set<MovieID> = []

    init(_ existing: [Download], scope: DownloadScope, sound: DownloadSound) {
        self.existing = existing
        self.scope = scope
        self.sound = sound
    }

    /// Whether the title known by `ids` needs nothing. `quality` is what the
    /// size `asked` resolves to for its file.
    func has(_ ids: [MovieID], at quality: DownloadQuality, asked: DownloadQuality) -> Bool {
        ids.contains(where: planned.contains) || existing.contains {
            guard $0.covers(ids) else { return false }
            return switch scope {
            case .missing: true
            case .missingSize: $0.meets(asked) || $0.meets(quality) || $0.isVersion(quality, sound: sound)
            case .everyTitle: $0.isVersion(quality, sound: sound)
            }
        }
    }

    mutating func plan(_ download: Download, _ ids: [MovieID]) {
        planned.formUnion(download.historyIDs)
        planned.formUnion(ids)
    }
}

extension DownloadItem {
    /// The item a new version of a title is kept under: the one its other
    /// versions have, so that they stay together with the title gone from
    /// the library, else `self`.
    public func joining(_ existing: [Download], ids: [MovieID]) -> DownloadItem {
        for download in existing {
            guard let shared = download.historyIDs.first(where: ids.contains) else { continue }
            switch (self, download.item) {
            case (.film, .film): return .film(shared)
            case let (.episode, .episode(_, show)): return .episode(shared, show: show)
            default: continue
            }
        }
        return self
    }
}
