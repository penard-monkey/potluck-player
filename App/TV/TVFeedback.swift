// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The Apple TV app has no Send Feedback: OrfisKit, the form and what sends
/// it, is not built for tvOS and is never edited here. This stands in for
/// `App/Model/Feedback.swift`, which the TV target leaves out, so that the
/// code both apps share needs no change. Nothing is ever sent.
enum Feedback {
    static var isAvailable: Bool { false }

    static func sendWaiting() {}

    #if DEBUG
    static func send(bug: Bool, message: String) async -> String {
        "the Apple TV app does not send feedback"
    }
    #endif
}
