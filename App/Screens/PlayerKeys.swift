// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Potluck Player contributors

import SwiftUI

/// What the keyboard does in the player.
enum PlayerKey: CaseIterable {
    /// Space.
    case playOrPause
    /// The left and right arrows: 10 seconds back, 30 forward.
    case back, forward
    /// The same with Command, in a list.
    case previous, next
    /// Escape.
    case close
}

#if os(iOS)
/// Takes the player's keys for as long as it is on screen, the controls up
/// or not.
///
/// Not SwiftUI's `keyboardShortcut`: iPadOS gives a plain arrow to the focus
/// system first, which moves between buttons with it, so the shortcut got
/// it only now and then. A `UIKeyCommand` can ask to come before the system.
///
/// Escape is the other way round: the system never hands it to a
/// `UIKeyCommand`, and SwiftUI's shortcut gets it, from a button nobody
/// sees.
struct PlayerKeys: View {
    let press: (PlayerKey) -> Void

    var body: some View {
        ZStack {
            KeyCommands(press: press)
            Button("") { press(.close) }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
        }
    }
}

private struct KeyCommands: UIViewRepresentable {
    let press: (PlayerKey) -> Void

    func makeUIView(context _: Context) -> KeyView { KeyView() }
    func updateUIView(_ view: KeyView, context _: Context) { view.press = press }

    final class KeyView: UIView {
        var press: ((PlayerKey) -> Void)?

        override var canBecomeFirstResponder: Bool { true }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Also takes the keyboard from a search field left behind the
            // player, which would go on taking the keys.
            if window != nil { becomeFirstResponder() }
        }

        override var keyCommands: [UIKeyCommand]? {
            PlayerKey.allCases.compactMap { key in
                let (input, modifiers): (String, UIKeyModifierFlags)
                switch key {
                case .playOrPause: (input, modifiers) = (" ", [])
                case .back: (input, modifiers) = (UIKeyCommand.inputLeftArrow, [])
                case .forward: (input, modifiers) = (UIKeyCommand.inputRightArrow, [])
                case .previous: (input, modifiers) = (UIKeyCommand.inputLeftArrow, .command)
                case .next: (input, modifiers) = (UIKeyCommand.inputRightArrow, .command)
                case .close: return nil
                }
                let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: #selector(pressed))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }

        /// Escape, when a search is still on in the page behind the player:
        /// its Cancel takes the shortcut, but not the key itself.
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) {
                press?(.close)
            } else {
                super.pressesBegan(presses, with: event)
            }
        }

        @objc private func pressed(_ command: UIKeyCommand) {
            let withCommand = command.modifierFlags.contains(.command)
            switch command.input {
            case " ": press?(.playOrPause)
            case UIKeyCommand.inputLeftArrow: press?(withCommand ? .previous : .back)
            case UIKeyCommand.inputRightArrow: press?(withCommand ? .next : .forward)
            default: break
            }
        }
    }
}
#else
/// Takes the player's keys for as long as it is on screen, the controls up
/// or not: buttons nobody sees, each with its shortcut.
struct PlayerKeys: View {
    let press: (PlayerKey) -> Void

    var body: some View {
        ZStack {
            ForEach(PlayerKey.allCases, id: \.self) { key in
                Button("") { press(key) }.keyboardShortcut(shortcut(for: key))
            }
        }
        .buttonStyle(.plain)
        .opacity(0)
    }

    private func shortcut(for key: PlayerKey) -> KeyboardShortcut {
        switch key {
        case .playOrPause: KeyboardShortcut(.space, modifiers: [])
        case .back: KeyboardShortcut(.leftArrow, modifiers: [])
        case .forward: KeyboardShortcut(.rightArrow, modifiers: [])
        case .previous: KeyboardShortcut(.leftArrow, modifiers: .command)
        case .next: KeyboardShortcut(.rightArrow, modifiers: .command)
        case .close: .cancelAction
        }
    }
}
#endif
