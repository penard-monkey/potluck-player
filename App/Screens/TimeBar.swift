// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import PlayerKit
import SwiftUI

/// The player's time bar: the time played, the bar, and the length. It
/// follows its own drag (`TimeScrub` says why it is not a `Slider`): while
/// dragged, a bubble over the thumb shows the time it will go to, the
/// labels follow it, and moving the finger away from the bar slows it
/// down for fine control. Letting go seeks there.
struct TimeBar: View {
    let position: Duration
    let length: Duration
    let isEnabled: Bool
    /// The drag starts and ends: the screen keeps its controls up meanwhile.
    let onDragging: (Bool) -> Void
    let onSeek: (Duration) -> Void

    @State private var scrub: TimeScrub?
    @GestureState private var isTouching = false
    @State private var bubbleSize = CGSize(width: 60, height: 30)

    private static let barHeight = 44.0

    var body: some View {
        let lengthSeconds = length.inSeconds
        let shown = scrub?.target ?? min(position.inSeconds, lengthSeconds)
        HStack(spacing: 12) {
            Text(Duration.seconds(shown).formattedAsTime)
                .monospacedDigit()
            bar(shown: shown, length: lengthSeconds)
            // While dragging, what is left after the place it goes to.
            Text(scrub.map { "−" + Duration.seconds(lengthSeconds - $0.target).formattedAsTime } ?? length.formattedAsTime)
                .monospacedDigit()
        }
        .font(.callout)
    }

    private func bar(shown: Double, length: Double) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let fraction = length > 0 ? min(max(shown / length, 0), 1) : 0
            let thumbX = fraction * width
            let isDragging = scrub != nil
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.3))
                    .frame(height: isDragging ? 6 : 4)
                Capsule()
                    .fill(.white)
                    .frame(width: thumbX, height: isDragging ? 6 : 4)
                Circle()
                    .fill(.white)
                    .frame(width: isDragging ? 24 : 14, height: isDragging ? 24 : 14)
                    .shadow(color: .black.opacity(0.3), radius: 2)
                    .offset(x: thumbX - (isDragging ? 12 : 7))
            }
            .frame(maxHeight: .infinity)
            .overlay {
                if let scrub {
                    // Over the thumb, kept inside the bar's ends.
                    let half = bubbleSize.width / 2
                    bubble(for: scrub)
                        .fixedSize()
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { bubbleSize = $0 }
                        .position(
                            x: min(max(thumbX, half), max(width - half, half)),
                            y: Self.barHeight / 2 - 18 - bubbleSize.height / 2
                        )
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(drag(width: width, length: length), including: isEnabled ? .all : .none)
            .onChange(of: isTouching) { _, touching in
                // A drag the system took away (a call, a system gesture)
                // has no end: drop it without seeking. A drag that ended
                // was already handled, and onEnded comes first.
                guard !touching else { return }
                DispatchQueue.main.async {
                    if scrub != nil {
                        scrub = nil
                        onDragging(false)
                    }
                }
            }
        }
        .frame(height: Self.barHeight)
        .opacity(isEnabled ? 1 : 0.5)
        // VoiceOver, Full Keyboard Access and UI tests see a slider.
        .accessibilityRepresentation {
            Slider(value: Binding(get: { shown }, set: { onSeek(.seconds($0)) }), in: 0 ... max(length, 1))
                .accessibilityLabel("Time")
                .accessibilityValue("\(Duration.seconds(shown).formattedAsTime) of \(Duration.seconds(length).formattedAsTime)")
                .disabled(!isEnabled)
        }
        .animation(.easeOut(duration: 0.15), value: scrub == nil)
    }

    private func drag(width: Double, length: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                let distance = value.location.y - Self.barHeight / 2
                if var current = scrub {
                    current.move(to: value.location.x, distanceFromBar: distance)
                    scrub = current
                } else {
                    scrub = TimeScrub(length: length, width: width, position: position.inSeconds, x: value.startLocation.x)
                    scrub?.move(to: value.location.x, distanceFromBar: distance)
                    onDragging(true)
                }
            }
            .onEnded { _ in
                guard let target = scrub?.target else { return }
                scrub = nil
                onSeek(.seconds(target))
                onDragging(false)
            }
    }

    private func bubble(for scrub: TimeScrub) -> some View {
        VStack(spacing: 1) {
            Text(Duration.seconds(scrub.target).formattedAsTime)
                .font(.callout.weight(.semibold).monospacedDigit())
            if let speed = speedLabel(scrub.speed) {
                Text(speed)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.black.opacity(0.7), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.25)))
    }

    private func speedLabel(_ speed: Double) -> String? {
        switch speed {
        case 0.5: "Half-Speed Scrubbing"
        case 0.25: "Quarter-Speed Scrubbing"
        case ..<0.25: "Fine Scrubbing"
        default: nil
        }
    }
}
