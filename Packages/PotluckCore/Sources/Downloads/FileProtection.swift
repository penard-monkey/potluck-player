// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The protection of everything a download writes: readable and writable
/// once the device has been unlocked after starting, and from then on
/// while it is locked. A download carries on with the display off, when
/// the system wakes the app to keep segments, write `parts.json` and
/// `downloads.json`, and join the file; under complete protection each of
/// those would fail while the device is locked.
///
/// Set where the files are made: on the folders, which new files take
/// their class from, and on each file written or moved in, since a file
/// moved keeps its own class. The Mac has no classes; nothing is done
/// there.
enum FileProtection {
    /// The options to write a file of a download with.
    static var writing: Data.WritingOptions {
        #if os(iOS) || os(visionOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        [.atomic]
        #endif
    }

    /// The attributes to create a file or a folder of a download with.
    static var attributes: [FileAttributeKey: Any]? {
        #if os(iOS) || os(visionOS)
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        nil
        #endif
    }

    /// Sets the class on a file or folder that is already there: a folder
    /// made earlier, or a file moved in from the system's downloader.
    static func apply(to url: URL) {
        #if os(iOS) || os(visionOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path
        )
        #endif
    }

    /// Makes a folder of a download (and those above it), with the class.
    static func createFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
        apply(to: url)
    }
}
