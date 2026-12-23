// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

/// How one sitting goes from an entry of its list to another, given where
/// the person is: looking at the player, listening with the device locked,
/// watching the Picture in Picture window, or watching a TV over AirPlay.
public enum EntryChange: Sendable, Equatable {
    /// The app is in front: when an entry ends, the next is offered with a
    /// countdown. Next and Previous go at once.
    case countdown
    /// Nobody is looking at a countdown, and the next entry can play where
    /// this one does: it starts straight away.
    case atOnce
    /// The next entry cannot play where the person is: it waits until the
    /// app is in front again.
    case whenInFront

    /// Where the app is.
    public enum Place: Sendable, Equatable {
        case inFront
        /// On screen and not in use: Control Center is down, a call comes
        /// in, or the device is on its way to being locked.
        case inactive
        /// Another app is in front, or the device is locked.
        case background
    }

    /// - Parameters:
    ///   - soundAlone: only the sound plays (audio only), which goes on in
    ///     the background.
    ///   - inWindow: the picture is in the Picture in Picture window.
    ///   - windowCanShow: that window can show the entry to go to.
    ///   - onDevice: the picture is on an AirPlay device, which plays on
    ///     with the app in the background.
    ///   - deviceCanShow: that device can show the entry to go to.
    public init(
        place: Place, soundAlone: Bool, inWindow: Bool, windowCanShow: Bool, onDevice: Bool, deviceCanShow: Bool
    ) {
        self = if inWindow {
            windowCanShow ? .atOnce : .whenInFront
        } else {
            switch place {
            case .inFront: .countdown
            case .inactive: soundAlone || onDevice ? .countdown : .whenInFront
            case .background: soundAlone || (onDevice && deviceCanShow) ? .atOnce : .whenInFront
            }
        }
    }
}
