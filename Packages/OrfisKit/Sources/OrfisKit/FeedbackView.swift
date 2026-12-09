// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bret Hash. OrfisKit is MIT-licensed: see sdk-swift/LICENSE.

import SwiftUI

/// The feedback form. Present it in a sheet, a window, or a visionOS ornament.
///
/// ```swift
/// .sheet(isPresented: $showingFeedback) { OrfisFeedbackView() }
/// ```
///
/// Two fields, as designed: one picker for Feedback or Bug, and one text box. Choosing Bug
/// reveals a disclosure that names what will be attached and lets the person read it or refuse it.
public struct OrfisFeedbackView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model = FeedbackFormModel()

    private let title: String

    public init(title: String = "Send feedback") {
        self.title = title
    }

    public var body: some View {
        Group {
            if model.submitted {
                thanks
            } else {
                form
            }
        }
        .frame(minWidth: 340, idealWidth: 420)
        .task { await model.prepare() }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title3.weight(.semibold))
                Text("One question, then tell us what happened. We read all of it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Picker("What kind of message is this?", selection: $model.type) {
                ForEach(OrfisFeedbackType.allCases) { type in
                    Text(type.label).tag(type)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: model.type) { _, _ in Task { await model.refreshPreview() } }

            VStack(alignment: .leading, spacing: 4) {
                Text("Your message").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $model.message)
                    .frame(minHeight: 120)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Your message")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Email (optional — only if you want a reply)")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("", text: $model.contactEmail)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Email, optional")
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    #endif
            }

            if model.type == .bug {
                disclosure
            }

            if let failure = model.failure {
                Text(failure).font(.callout).foregroundStyle(.red)
            }

            HStack {
                if let remaining = model.remainingCharacters {
                    Text("\(remaining) more character\(remaining == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bordered)
                Button(model.sending ? "Sending…" : "Send") {
                    Task { await model.submit() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.sending || !model.canSend)
            }
        }
        .padding(20)
    }

    private var disclosure: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.disclosureSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 16) {
                Button(model.showingData ? "Hide" : "View what is included") {
                    model.showingData.toggle()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.tint)

                Toggle("Do not include it", isOn: $model.withholdDiagnostics)
                    .toggleStyle(.checkbox_compat)
                    .font(.caption)
            }

            if model.showingData {
                ScrollView {
                    Text(model.previewText)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 160)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
    }

    /// A buffered submission gets its own sentence rather than the same one: "we have it" and
    /// "this device has it, and will keep trying" are different promises to make to someone.
    private var thanks: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Thank you").font(.title3.weight(.semibold))
            Text(
                model.queued
                    ? "We could not reach the network, so your note is saved on this device and will send itself as soon as the connection is back. Nothing else is needed from you."
                    : "Your note is in the queue. Nothing else is needed from you."
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
    }
}

@MainActor
@Observable
final class FeedbackFormModel {
    var type: OrfisFeedbackType = .feedback
    var message = ""
    var contactEmail = ""
    var withholdDiagnostics = false
    var showingData = false
    var sending = false
    var submitted = false
    var queued = false
    var failure: String?

    private var previewText_ = "Gathering…"
    private var streamCount = 0
    private var entryCount = 0
    private let openedAt = Date()

    var previewText: String { previewText_ }

    var canSend: Bool {
        message.trimmingCharacters(in: .whitespacesAndNewlines).count >= orfisMessageMinimum
    }

    var remainingCharacters: Int? {
        let missing = orfisMessageMinimum - message.trimmingCharacters(in: .whitespacesAndNewlines).count
        return missing > 0 ? missing : nil
    }

    /// Specific rather than vague: a count the reader can check against what the viewer shows.
    var disclosureSummary: String {
        let base = "Diagnostic data will be included so we can reproduce this."
        let detail = entryCount == 0
            ? " That is your device and app version — no recent log lines were found."
            : " That is your device, plus \(entryCount) recent log line\(entryCount == 1 ? "" : "s") from this app."
        return base + detail + " Addresses, tokens, email addresses and file paths are removed before it is sent."
    }

    func prepare() async {
        await refreshPreview()
    }

    func refreshPreview() async {
        let (device, streams) = await Orfis.shared.previewDiagnostics(for: type)
        streamCount = streams.count
        entryCount = streams.reduce(0) { $0 + $1.entries.count }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var parts: [String] = []
        if let deviceJSON = try? encoder.encode(device), let text = String(data: deviceJSON, encoding: .utf8) {
            parts.append("device \(text)")
        }
        for stream in streams {
            if let json = try? encoder.encode(stream.entries), let text = String(data: json, encoding: .utf8) {
                parts.append("\(stream.kind) \(text)")
            }
        }
        previewText_ = parts.joined(separator: "\n\n")
    }

    func submit() async {
        failure = nil
        sending = true
        defer { sending = false }

        do {
            let outcome = try await Orfis.shared.submit(
                type: type,
                message: message,
                contactEmail: contactEmail,
                includeDiagnostics: !withholdDiagnostics,
                elapsedMs: Int(Date().timeIntervalSince(openedAt) * 1000)
            )
            queued = outcome == .queued
            submitted = true
        } catch {
            failure = (error as? OrfisError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// `.checkbox` exists only on macOS; everywhere else a switch is the platform-native equivalent.
private extension ToggleStyle where Self == SwitchToggleStyle {
    static var checkbox_compat: some ToggleStyle {
        #if os(macOS)
        return .checkbox
        #else
        return .switch
        #endif
    }
}
