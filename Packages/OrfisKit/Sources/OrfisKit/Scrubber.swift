// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bret Hash. OrfisKit is MIT-licensed: see sdk-swift/LICENSE.

import Foundation

/// Swift port of `packages/shared/src/scrub.ts`.
///
/// The rules are duplicated rather than shared because there is no sane way to run the
/// TypeScript on-device, and the guarantee they encode — that a secret never leaves the machine —
/// is worth the duplication. `ScrubberTests` mirrors the TypeScript test cases one for one, so a
/// change to one side that is not made on the other shows up as a failing test.
public enum Scrubber {
    public static let redacted = "[redacted]"

    /// Longest single string the scrubber will process, mirroring MAX_SCRUB_CHARS in scrub.ts —
    /// belt and braces so a future regex edit cannot run unbounded on one long on-device log line.
    private static let maxScrubChars = 8_000

    /// Bounded to RFC 5321 lengths. See the TypeScript counterpart: the unbounded form is
    /// quadratic on a long dotted run, because the local-part class contains `.` and the engine
    /// rescans it from every start position. NSRegularExpression backtracks the same way.
    private static let email = try! NSRegularExpression(
        pattern: "[A-Za-z0-9._%+-]{1,64}@(?:[A-Za-z0-9-]{1,63}\\.){1,8}[A-Za-z]{2,24}")
    private static let ipv4 = try! NSRegularExpression(
        pattern: "\\b(?:(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)\\b")
    private static let ipv6 = try! NSRegularExpression(
        pattern: "\\b(?:[A-Fa-f0-9]{1,4}:){2,7}[A-Fa-f0-9]{1,4}\\b")
    /// Bare `token` is listed for the same reason as the TypeScript rule: real reports paste
    /// `token=sk_live_…`. `access_token`/`refresh_token` still need their own entries — there is
    /// no word boundary before the `token` inside them.
    private static let labeledSecret = try! NSRegularExpression(
        pattern: "\\b(authorization|bearer|api[-_ ]?key|access[-_ ]?token|refresh[-_ ]?token|token|secret|password|passwd|session[-_ ]?id)\\b[\"']?\\s*[:=]\\s*[\"']?([^\\s\"',;)]+)",
        options: [.caseInsensitive])
    /// Vendor-prefixed secret keys: Stripe secret/restricted, OpenAI, GitHub, Slack, AWS. Stripe
    /// `pk_` publishable keys are deliberately absent — publishable keys are not secrets.
    private static let vendorSecret = try! NSRegularExpression(
        pattern: "\\b(?:[sr]k_(?:live|test)_[A-Za-z0-9]{8,}|sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16})\\b")
    private static let highEntropy = try! NSRegularExpression(
        pattern: "\\b[A-Za-z0-9+/_-]{32,}={0,2}\\b")
    private static let urlWithQuery = try! NSRegularExpression(
        pattern: "((?:https?://|/)[^\\s\"'<>?]*)\\?[^\\s\"'<>]*")
    private static let posixHome = try! NSRegularExpression(
        pattern: "(/(?:Users|home))/[^/\\s\"']+")
    private static let cardCandidate = try! NSRegularExpression(
        pattern: "\\b(?:\\d[ -]?){12,18}\\d\\b")

    /// Full pass, for log lines and any other machine-generated text.
    public static func scrub(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        // Truncate before any regex runs, mirroring scrubText in scrub.ts.
        var out = input.count > maxScrubChars ? String(input.prefix(maxScrubChars)) + "… [truncated]" : input

        out = replaceKeepingLabel(labeledSecret, in: out)
        out = replaceAll(vendorSecret, in: out, with: redacted)
        out = replaceAll(email, in: out, with: redacted)
        out = replaceKeepingPath(urlWithQuery, in: out)
        out = replaceKeepingRoot(posixHome, in: out)
        out = replaceAll(ipv4, in: out, with: redacted)
        out = replaceAll(ipv6, in: out, with: redacted)
        out = replaceMatching(cardCandidate, in: out) { redactIfCardLike($0) }
        out = replaceMatching(highEntropy, in: out) { looksHighEntropy($0) ? redacted : $0 }

        return out
    }

    /// Narrow pass, for text a person wrote on purpose. See the TypeScript counterpart for why
    /// an email address in a feedback message is content rather than leakage.
    public static func scrubSecretsOnly(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        var out = input
        out = replaceKeepingLabel(labeledSecret, in: out)
        out = replaceAll(vendorSecret, in: out, with: redacted)
        out = replaceMatching(cardCandidate, in: out) { redactIfCardLike($0) }
        return out
    }

    // MARK: - Digit runs

    /// Milliseconds since the epoch, roughly 2001 to 2033. About one 13-digit number in ten
    /// satisfies Luhn by chance, and a redacted timestamp ruins the log line being read.
    static func looksLikeEpochMillis(_ digits: String) -> Bool {
        guard digits.count == 13, let value = Int(digits) else { return false }
        return value >= 1_000_000_000_000 && value < 2_000_000_000_000
    }

    public static func passesLuhn(_ digits: String) -> Bool {
        var sum = 0
        var double = false
        for character in digits.reversed() {
            guard var digit = character.wholeNumberValue, (0...9).contains(digit) else { return false }
            if double {
                digit *= 2
                if digit > 9 { digit -= 9 }
            }
            sum += digit
            double.toggle()
        }
        return sum % 10 == 0
    }

    private static func redactIfCardLike(_ match: String) -> String {
        let digits = match.filter(\.isNumber)
        if looksLikeEpochMillis(digits) { return match }
        return passesLuhn(digits) ? redacted : match
    }

    private static func looksHighEntropy(_ s: String) -> Bool {
        guard Set(s).count >= 12 else { return false }
        return s.contains(where: \.isNumber) && s.contains(where: \.isLetter)
    }

    // MARK: - Regex plumbing

    private static func replaceAll(_ regex: NSRegularExpression, in input: String, with replacement: String) -> String {
        regex.stringByReplacingMatches(
            in: input, range: NSRange(input.startIndex..., in: input), withTemplate: replacement)
    }

    /// `api_key=abc` becomes `api_key=[redacted]` — the label is diagnostic, the value is not.
    private static func replaceKeepingLabel(_ regex: NSRegularExpression, in input: String) -> String {
        regex.stringByReplacingMatches(
            in: input, range: NSRange(input.startIndex..., in: input), withTemplate: "$1=\(redacted)")
    }

    private static func replaceKeepingPath(_ regex: NSRegularExpression, in input: String) -> String {
        regex.stringByReplacingMatches(
            in: input, range: NSRange(input.startIndex..., in: input), withTemplate: "$1?\(redacted)")
    }

    private static func replaceKeepingRoot(_ regex: NSRegularExpression, in input: String) -> String {
        regex.stringByReplacingMatches(
            in: input, range: NSRange(input.startIndex..., in: input), withTemplate: "$1/\(redacted)")
    }

    /// Replacement that depends on the matched text, applied back to front so earlier ranges stay valid.
    private static func replaceMatching(
        _ regex: NSRegularExpression,
        in input: String,
        transform: (String) -> String
    ) -> String {
        let matches = regex.matches(in: input, range: NSRange(input.startIndex..., in: input))
        guard !matches.isEmpty else { return input }

        var out = input
        for match in matches.reversed() {
            guard let range = Range(match.range, in: out) else { continue }
            out.replaceSubrange(range, with: transform(String(out[range])))
        }
        return out
    }
}
