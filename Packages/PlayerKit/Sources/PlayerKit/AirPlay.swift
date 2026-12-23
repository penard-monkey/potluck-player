// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if !os(tvOS)
import AVFoundation
import AVKit
import Observation
import SwiftUI

/// Sending films to an AirPlay device: a TV that takes AirPlay 2 (most LG
/// TVs since 2018, most Rokus, Samsungs, an Apple TV).
///
/// The app's everyday engines cannot send video over AirPlay; AVPlayer can.
/// So when a device is chosen the app hands playback over to an
/// `AirPlayPlayer`, and hands it back when the device is let go of. This
/// says when a device may have been chosen, and which.
///
/// On an iPhone or iPad the device is chosen for the whole system, in the
/// AirPlay button or Control Center, and its name is known. On the Mac it
/// is chosen for one player, in the AirPlay button, and macOS does not say
/// which device it is.
@MainActor
@Observable
public final class AirPlay {
    public static let shared = AirPlay()

    /// The player every `AirPlayPlayer` plays on, and that the Mac's
    /// AirPlay button chooses a device for.
    @ObservationIgnored let player = AVPlayer()

    /// The AirPlay device the system's sound goes to now, by its name. On
    /// an iPhone or iPad only, and it may be a speaker rather than a TV.
    public private(set) var routeName: String?

    /// A device that is not there, for trying the hand-over in a debug build
    /// with no TV: set by `pretend(_:)`.
    public private(set) var pretendDevice: String?

    /// Whether the Mac's player was last seen sending to a device. The
    /// choice stays with the player, so the next film goes there too.
    public private(set) var macPlayerIsSending = false

    /// Called whenever a device may have been chosen or let go of: the
    /// system's route changed, or the Mac's AirPlay menu closed. True when
    /// a device may now have been chosen; false when one was let go of. One
    /// listener, the playback in progress.
    @ObservationIgnored public var onRouteChange: ((_ mayHaveChosen: Bool) -> Void)?

    /// Called when the system takes the sound from what plays, or gives it
    /// back (iPhone and iPad). One listener, the playback in progress.
    @ObservationIgnored public var onSoundEvent: ((SoundEvent) -> Void)?

    @ObservationIgnored private var interruptionObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var routeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var externalObservation: NSKeyValueObservation?

    private init() {
        player.allowsExternalPlayback = true
        #if os(macOS)
        externalObservation = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] player, _ in
            let sending = player.isExternalPlaybackActive
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.macPlayerIsSending = sending } }
        }
        #endif
    }

    /// The device playback should go to, as far as is known: a pretend
    /// device, the system's AirPlay route, or the Mac player's last.
    public var isRouted: Bool {
        pretendDevice != nil || routeName != nil || macPlayerIsSending
    }

    /// The name to show, when it is known.
    public var deviceName: String? {
        pretendDevice ?? routeName
    }

    /// Sets up sound for a film and starts following the route. Called when
    /// playback starts. On an iPhone or iPad, a film is long-form video: it
    /// plays with the silent switch on, and AirPlay offers TVs for it.
    public func prepareForPlayback() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
        try? session.setActive(true)
        if routeObserver == nil {
            routeObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
            ) { note in
                let lost = Self.lostTheOutput(note)
                MainActor.assumeIsolated {
                    AirPlay.shared.routeChanged()
                    if lost { AirPlay.shared.onSoundEvent?(.outputLost) }
                }
            }
        }
        if interruptionObserver == nil {
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
            ) { note in
                guard let event = Self.interruption(note) else { return }
                MainActor.assumeIsolated { AirPlay.shared.onSoundEvent?(event) }
            }
        }
        routeName = Self.currentRouteName()
        #endif
    }

    #if os(iOS)
    /// Makes sure the audio session is active while something plays, and
    /// gives the system's error code when it cannot be. mpv and VLC both
    /// make it inactive as a stream closes, on threads of their own: one
    /// that closes just as the next starts takes the sound from it, and in
    /// the background an app with no sound is suspended.
    public func keepSoundActive() -> Int? {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            return nil
        } catch {
            return (error as NSError).code
        }
    }
    #endif

    /// For trying the hand-over with no TV, in debug builds: as though a
    /// device named `name` had been chosen, or let go of when nil. An
    /// `AirPlayPlayer` then plays here but counts as sending.
    public func pretend(_ name: String?) {
        pretendDevice = name
        onRouteChange?(name != nil)
    }

    /// The Mac's AirPlay menu closed: a device may have been chosen. macOS
    /// does not say whether one was, until something plays.
    func menuClosed() {
        onRouteChange?(true)
    }

    #if os(iOS)
    private func routeChanged() {
        let name = Self.currentRouteName()
        guard name != routeName else { return }
        routeName = name
        onRouteChange?(name != nil)
    }

    /// Whether what the sound went to is gone: headphones unplugged. An
    /// AirPlay device let go of is `onRouteChange`'s, and plays on here.
    private nonisolated static func lostTheOutput(_ note: Notification) -> Bool {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
        else { return false }
        let before = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
        return before?.outputs.contains { $0.portType == .airPlay } != true
    }

    private nonisolated static func interruption(_ note: Notification) -> SoundEvent? {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw)
        else { return nil }
        switch type {
        case .began: return .interrupted
        case .ended:
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            return .interruptionEnded(mayResume: AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume))
        @unknown default: return nil
        }
    }

    private static func currentRouteName() -> String? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay }?.portName
    }
    #endif
}

/// The AirPlay button: opens the system's list of devices.
public struct AirPlayButton: View {
    public init() {}

    public var body: some View {
        RoutePicker()
            .frame(width: 44, height: 44)
            .accessibilityLabel("AirPlay")
    }
}

#if os(macOS)
private struct RoutePicker: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.player = AirPlay.shared.player
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(.white, for: .normal)
        picker.delegate = context.coordinator
        return picker
    }

    func updateNSView(_: AVRoutePickerView, context _: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        func routePickerViewDidEndPresentingRoutes(_: AVRoutePickerView) {
            MainActor.assumeIsolated { AirPlay.shared.menuClosed() }
        }
    }
}
#else
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context _: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        picker.activeTintColor = .tintColor
        return picker
    }

    func updateUIView(_: AVRoutePickerView, context _: Context) {}
}
#endif
#endif
