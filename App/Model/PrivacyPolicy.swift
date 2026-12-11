// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import Foundation

/// The privacy policy, published with the information site (`site/`).
/// App Review asks for a link inside the app as well as in App Store
/// Connect (guideline 5.1.1(i)): the servers screen and, on the Mac, the app
/// menu open it; the Apple TV, which has no browser, shows the address.
enum PrivacyPolicy {
    static let url = URL(string: "https://potluck-player.davidpena.online/privacy.html")!
}
