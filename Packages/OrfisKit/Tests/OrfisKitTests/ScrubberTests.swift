// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Bret Hash. OrfisKit is MIT-licensed: see sdk-swift/LICENSE.

import Testing
@testable import OrfisKit

/// Mirrors `packages/shared/src/scrub.test.ts` case for case. The two implementations must agree,
/// and these are what catch a change made on one side and not the other.
@Suite("Scrubber")
struct ScrubberTests {
    @Test("redacts email addresses")
    func email() {
        #expect(Scrubber.scrub("contact bret@example.com now") == "contact [redacted] now")
    }

    @Test("redacts labeled secrets while keeping the label")
    func labeledSecret() {
        #expect(Scrubber.scrub("Authorization: Bearer abc123def").contains("Authorization=[redacted]"))
        #expect(Scrubber.scrub("api_key=sk-live-9f8a7b") == "api_key=[redacted]")
    }

    @Test("keeps the URL path but drops the query string")
    func queryString() {
        #expect(Scrubber.scrub("GET /v1/orders?token=abc&id=7 200") == "GET /v1/orders?[redacted] 200")
    }

    @Test("redacts the username segment of home directory paths")
    func homePath() {
        #expect(Scrubber.scrub("open /Users/bret/Documents/x.pdf") == "open /Users/[redacted]/Documents/x.pdf")
    }

    @Test("redacts IPv4 addresses")
    func ipv4() {
        #expect(Scrubber.scrub("from 192.168.1.44 ok") == "from [redacted] ok")
    }

    @Test("redacts card numbers")
    func cardNumber() {
        #expect(Scrubber.scrub("paid with 4111 1111 1111 1111") == "paid with [redacted]")
    }

    @Test("leaves millisecond timestamps intact, including ones that satisfy Luhn")
    func epochMillis() {
        #expect(Scrubber.scrub("at 1755043200000 done") == "at 1755043200000 done")
        #expect(Scrubber.passesLuhn("1786685000070"))
        #expect(Scrubber.scrub("cache ready at 1786685000070") == "cache ready at 1786685000070")
    }

    @Test("redacts a 13-digit card-like run outside the epoch range")
    func shortCard() {
        #expect(Scrubber.scrub("card 4222222222222") == "card [redacted]")
    }

    @Test("redacts high-entropy tokens but not repetitive long runs")
    func highEntropy() {
        #expect(Scrubber.scrub("jwt eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9x").contains("[redacted]"))
        #expect(!Scrubber.scrub(String(repeating: "a", count: 36)).contains("[redacted]"))
    }

    @Test("leaves ordinary prose untouched")
    func prose() {
        let text = "The export button does nothing when I click it twice."
        #expect(Scrubber.scrub(text) == text)
    }

    @Test("the narrow pass keeps content but removes credentials")
    func secretsOnly() {
        let input = "mail me at bret@example.com, I clicked /orders?id=3 and it broke"
        // An email and a URL in a message a person wrote are content, not leakage.
        #expect(Scrubber.scrubSecretsOnly(input) == input)
        #expect(Scrubber.scrubSecretsOnly("my api_key=sk_live_abc stopped") == "my api_key=[redacted] stopped")
        #expect(Scrubber.scrubSecretsOnly("card 4111111111111111 declined") == "card [redacted] declined")
    }

    @Test("Luhn accepts a card and rejects a plain timestamp")
    func luhn() {
        #expect(Scrubber.passesLuhn("4111111111111111"))
        #expect(!Scrubber.passesLuhn("1755043200000"))
    }

    @Test("redacts every occurrence, not just the first")
    func multiple() {
        let result = Scrubber.scrub("a@b.co and c@d.co and 10.0.0.1")
        #expect(!result.contains("a@b.co"))
        #expect(!result.contains("c@d.co"))
        #expect(!result.contains("10.0.0.1"))
    }

    @Test("handles empty and whitespace input")
    func empty() {
        #expect(Scrubber.scrub("") == "")
        #expect(Scrubber.scrub("   ") == "   ")
    }

    @Test("redacts unlabeled vendor keys in the full pass")
    func vendorKeysFull() {
        #expect(Scrubber.scrub("key AKIAIOSFODNN7EXAMPLE here") == "key [redacted] here")
        #expect(Scrubber.scrub("stripe sk_live_abcdefgh12345678 done").contains("[redacted]"))
        #expect(Scrubber.scrub("gh ghp_0123456789abcdefghij0123456789abcd x").contains("[redacted]"))
        #expect(Scrubber.scrub("slack xoxb-1234567890-abcdef token").contains("[redacted]"))
    }

    @Test("the narrow pass redacts unlabeled vendor keys")
    func vendorKeysNarrow() {
        let out = Scrubber.scrubSecretsOnly("pasted sk_live_abcdefgh12345678 by mistake")
        #expect(out.contains("[redacted]"))
        #expect(!out.contains("sk_live_"))
    }

    @Test("publishable pk_ keys are preserved by both passes")
    func publishableKeys() {
        let input = "product key pk_valleos_abcdefghij0123456789 routes fine"
        #expect(Scrubber.scrub(input) == input)
        #expect(Scrubber.scrubSecretsOnly(input) == input)
    }

    @Test("redacts a bare token= label in the narrow pass")
    func bareToken() {
        #expect(Scrubber.scrubSecretsOnly("log had token=sk_live_aabbccddeeff00112233 here").contains("token=[redacted]"))
    }

    @Test("redacts IPv6 addresses in the full pass")
    func ipv6Address() {
        let out = Scrubber.scrub("from 2001:db8:1234:5678:9abc:def0:1234:5678 ok")
        #expect(out.contains("[redacted]"))
        #expect(!out.contains("2001"))
    }

    @Test("truncates an over-long input before scrubbing")
    func truncation() {
        let out = Scrubber.scrub(String(repeating: "a", count: 9000))
        #expect(out.contains("… [truncated]"))
        #expect(out.count < 9000)
    }
}
