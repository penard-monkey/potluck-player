// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

#if !os(tvOS)
import AVFoundation
import Foundation

/// Plays through Apple's AVPlayer, which is the only engine that can send a
/// film to an AirPlay device. It is used only while sending: the app hands
/// over to it when a TV is chosen and back to its everyday engine when the
/// TV is let go of (`AirPlay`). It plays the server's converted version
/// (HLS), since receivers cannot open most files as they are.
///
/// Every `AirPlayPlayer` plays on one shared `AVPlayer`, because on the Mac
/// the AirPlay device is chosen for a player, not for the whole system, and
/// the choice must outlive one film. Only one is meant to play at a time.
@MainActor
public final class AirPlayPlayer: DiagnosablePlayer, VideoSurfaceProviding {
    public let events: AsyncStream<PlayerEvent>
    private let continuation: AsyncStream<PlayerEvent>.Continuation

    public private(set) var position: Duration = .zero

    /// Whether the picture is going to an AirPlay device rather than this
    /// screen. With a pretend device (`AirPlay.pretend`), true once the
    /// stream is ready. It is only worked out while a stream is ready: while
    /// one is loaded, or after a failure, it keeps its last value, so that
    /// carrying on from another copy is not taken for a device let go of.
    public private(set) var isSendingToDevice = false

    /// Called on every change of `isSendingToDevice`.
    public var onSendingChange: ((Bool) -> Void)?

    /// True for the player that plays while in Picture in Picture
    /// (`PictureInPicture`), which never sends to a device.
    public let isForPictureInPicture: Bool

    /// The item playing, for Picture in Picture's frames.
    package var currentItem: AVPlayerItem? { item }
    /// Called when another item is loaded, or none.
    package var onItemChange: ((AVPlayerItem?) -> Void)?
    /// Called once the item has opened.
    package var onReady: (() -> Void)?
    /// Whether the item has opened and can show its picture.
    public var isLoaded: Bool { isReady }
    /// Whether an item is still opening: false once it has opened, failed
    /// or was stopped.
    public var isOpening: Bool { item != nil && !isReady }

    /// The seconds and bytes AVPlayer has taken in. An AirPlay device that
    /// fetches the stream itself may report neither.
    public func intake() async -> Double? {
        guard let item, isReady else { return nil }
        let seconds = item.loadedTimeRanges.reduce(0) { $0 + $1.timeRangeValue.duration.seconds }
        let bytes = item.accessLog()?.events.reduce(0) { $0 + max(0, $1.numberOfBytesTransferred) } ?? 0
        return seconds == 0 && bytes == 0 ? nil : seconds + Double(bytes)
    }

    /// The picture, when it is shown on this screen.
    package let surface: PlatformView

    // Read in deinit, which is not on the main actor; otherwise only
    // touched on it.
    private let player: AVPlayer
    private nonisolated(unsafe) var timeObserver: Any?
    private nonisolated(unsafe) var notifications: [any NSObjectProtocol] = []
    private let layerView: PlayerLayerView
    private var item: AVPlayerItem?
    /// Whether `play` was asked for: false while only `prepare`d.
    private var wantsToPlay = false
    private var isReady = false
    /// Whether AVPlayer was told to play this item.
    private var hasStarted = false
    private var hasPlayed = false
    private var startAt: Duration = .zero
    private var legible: AVMediaSelectionGroup?
    private var audible: AVMediaSelectionGroup?
    public private(set) var rate = 1.0
    public private(set) var volume = 1.0
    private var externalObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var controlObservation: NSKeyValueObservation?
    private var controlCheck: Task<Void, Never>?

    /// `forPictureInPicture`: plays for Picture in Picture rather than for
    /// an AirPlay device; it then never sends to one.
    public init(forPictureInPicture: Bool = false) {
        isForPictureInPicture = forPictureInPicture
        (events, continuation) = AsyncStream.makeStream()
        player = AirPlay.shared.player
        // For Picture in Picture the frames go to the window only: an
        // AVPlayer shown in a layer pauses when the app goes to the
        // background.
        layerView = PlayerLayerView(player: forPictureInPicture ? nil : player)
        surface = layerView
        externalObservation = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshSending() } }
        }
        controlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.controlChanged() } }
        }
        let observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 1), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.timePassed(time) }
        }
        timeObserver = observer
    }

    deinit {
        continuation.finish()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        notifications.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: Player

    public func play(_ url: URL, from position: Duration) {
        load(url, from: position)
        wantsToPlay = true
    }

    /// Loads `url` at `position` without starting it, so that the device
    /// it would go to can be seen (`isSendingToDevice`) before anything is
    /// stopped. `resume()` starts it.
    public func prepare(_ url: URL, from position: Duration) {
        load(url, from: position)
        wantsToPlay = false
    }

    public func resume() {
        guard item != nil else { return }
        wantsToPlay = true
        if isReady { start() }
    }

    public func pause() {
        wantsToPlay = false
        player.pause()
    }

    public func seek(to position: Duration) async {
        guard item != nil else { return }
        if !isReady {
            startAt = position
            return
        }
        let tolerance = CMTime(value: 1, timescale: 2)
        _ = await player.seek(to: position.cmTime, toleranceBefore: tolerance, toleranceAfter: tolerance)
        self.position = position
        continuation.yield(.position(position))
    }

    public func stop() {
        wantsToPlay = false
        unload()
    }

    public var subtitleTracks: [PlayerTrack] {
        tracks(in: legible, fallback: "Subtitles")
    }

    public var audioTracks: [PlayerTrack] {
        tracks(in: audible, fallback: "Track")
    }

    public func selectAudioTrack(_ id: PlayerTrack.ID) {
        guard let audible, let item, audible.options.indices.contains(id) else { return }
        item.select(audible.options[id], in: audible)
    }

    // Chapters: the converted version AirPlay plays has none, so the
    // default (no chapters) stands.

    public func setRate(_ rate: Double) {
        self.rate = rate
        // `play()` starts at the default rate; a stream already playing
        // changes now. The device may not follow every speed.
        player.defaultRate = Float(rate)
        if player.rate != 0 { player.rate = Float(rate) }
    }

    /// Only for Picture in Picture: an AirPlay device has a volume of its
    /// own. Night mode is not to be had here: AVPlayer lets nobody at the
    /// sound of a stream (HLS), so the default (none) stands.
    public func setVolume(_ volume: Double) {
        guard isForPictureInPicture else { return }
        self.volume = volume
        player.volume = Float(PlayerVolume.gain(volume))
    }

    /// AVFoundation's options of one kind, with their languages.
    private func tracks(in group: AVMediaSelectionGroup?, fallback: String) -> [PlayerTrack] {
        guard let group, let item else { return [] }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        return group.options.enumerated().map { index, option in
            PlayerTrack(
                id: index,
                title: option.displayName,
                languageCode: option.extendedLanguageTag ?? option.locale?.identifier,
                isForced: option.hasMediaCharacteristic(.containsOnlyForcedSubtitles),
                isDefault: group.defaultOption == option,
                isSelected: option == selected,
                isHearingImpaired: option.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility),
                fallbackName: "\(fallback) \(index + 1)"
            )
        }
        .numberingDuplicates()
    }

    public func selectSubtitleTrack(_ id: PlayerTrack.ID?) {
        guard let legible, let item else { return }
        let option = id.flatMap { legible.options.indices.contains($0) ? legible.options[$0] : nil }
        item.select(option, in: legible)
    }

    // MARK: DiagnosablePlayer

    public var diagnostics: PlayerDiagnostics {
        var result = PlayerDiagnostics()
        guard let item else { return result }
        if item.duration.isNumeric { result.duration = .seconds(item.duration.seconds) }
        let size = item.presentationSize
        if size.width > 0 {
            result.videoWidth = Int(size.width)
            result.videoHeight = Int(size.height)
        }
        if let event = item.accessLog()?.events.last {
            result.droppedFrames = event.numberOfDroppedVideoFrames
            if event.indicatedBitrate > 0 {
                result.videoCodec = "HLS at \(Int(event.indicatedBitrate / 1000)) kb/s"
            }
        }
        result.videoDecoder = "AVFoundation"
        result.videoOutput = isForPictureInPicture ? "Picture in Picture" : isSendingToDevice ? "AirPlay" : "AVPlayerLayer"
        if hasPlayed, item.tracks.contains(where: { $0.assetTrack?.mediaType == .audio && $0.isEnabled }) {
            result.audioOutput = "AVPlayer"
        }
        return result
    }

    // MARK: Loading

    private func load(_ url: URL, from position: Duration) {
        unload()
        self.position = position
        startAt = position
        let item = AVPlayerItem(url: url)
        // The converted version is made as it is played; a short buffer
        // starts sooner.
        item.preferredForwardBufferDuration = 10
        self.item = item
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.statusChanged() } }
        }
        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reachedTheEnd() }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                MainActor.assumeIsolated { self?.failed(error) }
            },
        ]
        // The AVPlayer is shared: what Picture in Picture was turned down
        // to is not for a device.
        player.volume = Float(PlayerVolume.gain(volume))
        player.allowsExternalPlayback = !isForPictureInPicture
        // On a TV the film plays on with the app in the background or the
        // device locked. By itself, a player shown in a layer may pause.
        player.audiovisualBackgroundPlaybackPolicy = isForPictureInPicture ? .automatic : .continuesIfPossible
        #if os(iOS)
        player.usesExternalPlaybackWhileExternalScreenIsActive = !isForPictureInPicture
        #endif
        player.replaceCurrentItem(with: item)
        onItemChange?(item)
    }

    private func unload() {
        statusObservation?.invalidate()
        statusObservation = nil
        notifications.forEach(NotificationCenter.default.removeObserver)
        notifications = []
        if let item, player.currentItem === item {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        let hadItem = item != nil
        item = nil
        isReady = false
        hasStarted = false
        controlCheck?.cancel()
        hasPlayed = false
        legible = nil
        audible = nil
        if hadItem { onItemChange?(nil) }
    }

    // MARK: What AVPlayer says

    private func statusChanged() {
        guard let item else { return }
        switch item.status {
        case .readyToPlay where !isReady:
            isReady = true
            Task { await becameReady(item) }
        case .failed:
            failed(item.error as NSError?)
        default:
            break
        }
    }

    private func becameReady(_ ready: AVPlayerItem) async {
        if startAt > .zero {
            let tolerance = CMTime(value: 1, timescale: 2)
            _ = await player.seek(to: startAt.cmTime, toleranceBefore: tolerance, toleranceAfter: tolerance)
        }
        guard ready === item else { return }
        legible = try? await ready.asset.loadMediaSelectionGroup(for: .legible)
        audible = try? await ready.asset.loadMediaSelectionGroup(for: .audible)
        guard ready === item else { return }
        if let legible { ready.select(nil, in: legible) }
        // The app chooses the tracks from the person's languages now.
        continuation.yield(.tracksLoaded)
        onReady?()
        refreshSending()
        if wantsToPlay { start() }
    }

    private func start() {
        hasStarted = true
        player.play()
    }

    /// AVPlayer was paused or started: by the app, or by the system
    /// (headphones unplugged, a call) or an AirPlay device's own remote,
    /// which the app is then told of.
    private func controlChanged() {
        guard differsFromWhatWasAsked, let item else { return }
        controlCheck?.cancel()
        controlCheck = Task { [weak self] in
            // At a stream's end AVPlayer pauses just before it says so.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, self.item === item, self.differsFromWhatWasAsked else { return }
            // An AirPlay device let go of: the app hands playback back.
            if !self.isForPictureInPicture, !self.isSendingToDevice { return }
            self.wantsToPlay.toggle()
            self.continuation.yield(self.wantsToPlay ? .resumed : .paused)
        }
    }

    private var differsFromWhatWasAsked: Bool {
        guard item != nil, isReady, hasStarted else { return false }
        switch player.timeControlStatus {
        case .paused: return wantsToPlay
        case .playing: return !wantsToPlay
        default: return false
        }
    }

    private func timePassed(_ time: CMTime) {
        guard isReady, time.isNumeric, player.rate != 0 || player.timeControlStatus == .playing else { return }
        position = .seconds(time.seconds)
        hasPlayed = true
        continuation.yield(.position(position))
    }

    private func reachedTheEnd() {
        guard item != nil else { return }
        // A stream that stops well short of its length was cut off.
        if let item, item.duration.isNumeric, position < .seconds(item.duration.seconds - 10) {
            failed(nil)
            return
        }
        unload()
        continuation.yield(.ended)
    }

    private func failed(_ error: NSError?) {
        guard item != nil else { return }
        let at = position
        let failure = Self.failure(error, hasPlayed: hasPlayed)
        unload()
        continuation.yield(.failed(failure, position: at))
    }

    /// Works out `isSendingToDevice` again. The player follows AVPlayer by
    /// itself; the app calls this when a pretend device comes or goes.
    public func refreshSending() {
        guard item != nil, isReady, !isForPictureInPicture else { return }
        let now = AirPlay.shared.pretendDevice != nil || player.isExternalPlaybackActive
        guard now != isSendingToDevice else { return }
        isSendingToDevice = now
        onSendingChange?(now)
    }

    /// AVPlayer's errors in the terms of `PlayerFailure`. Anything after the
    /// picture started, and anything from the network, is a lost
    /// connection, so that the app carries on from another copy.
    private static func failure(_ error: NSError?, hasPlayed: Bool) -> PlayerFailure {
        guard let error else { return .connectionLost }
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        if hasPlayed || error.domain == NSURLErrorDomain || underlying?.domain == NSURLErrorDomain {
            return .connectionLost
        }
        if error.domain == AVFoundationErrorDomain,
           [AVError.Code.fileFormatNotRecognized, .decoderNotFound, .failedToParse, .contentIsNotAuthorized]
           .map(\.rawValue).contains(error.code)
        {
            return .unsupportedMedia
        }
        return .engine(error.localizedDescription)
    }
}

extension Duration {
    fileprivate var cmTime: CMTime {
        CMTime(seconds: Double(components.seconds) + Double(components.attoseconds) / 1e18, preferredTimescale: 600)
    }
}

/// The view an AVPlayer draws in when its picture is on this screen.
private final class PlayerLayerView: PlatformView {
    private let playerLayer = AVPlayerLayer()

    init(player: AVPlayer?) {
        super.init(frame: CGRect(x: 0, y: 0, width: 640, height: 360))
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        #if os(macOS)
        wantsLayer = true
        layer?.addSublayer(playerLayer)
        #else
        layer.addSublayer(playerLayer)
        #endif
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    #if os(macOS)
    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }
    #endif
}
#endif
