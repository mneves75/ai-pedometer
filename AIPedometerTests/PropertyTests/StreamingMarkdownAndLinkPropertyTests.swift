import Foundation
import Testing

@testable import AIPedometer

@Suite("Property: Streaming Markdown and Link Policy")
@MainActor
struct StreamingMarkdownAndLinkPropertyTests {
    @Test("Incremental streaming accumulation matches single-shot rendering and strips raw HTML tags")
    func streamingChunkEquivalenceAndHTMLSanitization() throws {
        let tokens = [
            "Hello ", "**walker**! ", "Steps < 5,000 ", "and > 2,000 ",
            "<script>alert(1)</script>", "<img src=x onerror=alert(1)>",
            "<!-- hidden -->", "\n- Item 1\n- Item 2", " [link](https://example.com)"
        ]

        for seed: UInt64 in 1...80 {
            var rng = SeededGenerator(seed: seed)
            let count = rng.nextInt(in: 2...12)
            let fullText = (0..<count).map { _ in rng.nextElement(from: tokens) }.joined()

            let singleDoc = try AIChatMarkdown.parseDocument(from: fullText)
            let singleRendered = String(AIChatMarkdown.renderAttributedString(from: singleDoc).characters)

            var accumulator = AIStreamMarkdownAccumulator()
            let scalars = Array(fullText.unicodeScalars)
            var cursor = 0
            while cursor < scalars.count {
                let step = rng.nextInt(in: 1...9)
                let nextCursor = min(cursor + step, scalars.count)
                let prefix = String(String.UnicodeScalarView(scalars[..<nextCursor]))
                _ = accumulator.ingest(fullContent: prefix)
                cursor = nextCursor
            }
            let streamedDoc = accumulator.finalize()
            let streamedRendered = String(AIChatMarkdown.renderAttributedString(from: streamedDoc).characters)

            #expect(streamedRendered == singleRendered)
            #expect(!streamedRendered.contains("<script"))
            #expect(!streamedRendered.contains("<img"))
            #expect(!streamedRendered.contains("<!--"))
        }
    }

    @Test("AIChatLinkPolicy rejects non-https, credentials, loopback, and obfuscated IPs across generated URLs")
    func linkPolicySecurityInvariants() {
        let disallowedURLs = [
            "http://example.com",
            "javascript:alert(1)",
            "file:///etc/passwd",
            "https://user:pass@example.com/path",
            "https://localhost/admin",
            "https://sub.localhost.",
            "https://device.local./status",
            "https://127.0.0.1/metrics",
            "https://[::1]/",
            "https://2130706433/",
            "https://0x7f.0.0.1/",
            "https://0177.0.0.1/",
            "https://192.168.1.10/"
        ]

        for raw in disallowedURLs {
            if let url = URL(string: raw) {
                #expect(!AIChatLinkPolicy.isAllowed(url), "Expected rejection for \(raw)")
            }
        }

        let safeDomains = ["apple.com", "developer.apple.com", "example.org", "fitness.example.net"]
        for seed: UInt64 in 1...40 {
            var rng = SeededGenerator(seed: seed)
            let host = rng.nextElement(from: safeDomains)
            let pathSegment = "guide-\(rng.nextInt(in: 1...999))"
            let url = URL(string: "https://\(host)/\(pathSegment)")!

            var confirmation = AIChatLinkConfirmation()
            #expect(AIChatLinkPolicy.isAllowed(url))
            let requested = confirmation.request(url)
            #expect(requested)
            #expect(confirmation.pendingLink?.host == host)
            let confirmed = confirmation.confirm()
            #expect(confirmed == url)
            #expect(confirmation.pendingLink == nil)
        }
    }
}
