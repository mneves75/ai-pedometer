import Testing

@testable import AIPedometer

@Suite("AIStreamMarkdownAccumulator Tests")
struct AIStreamMarkdownAccumulatorTests {
    @Test(
        "Live Markdown limit counts characters, not UTF-8 bytes",
        arguments: [
            String(repeating: "a", count: 8),
            String(repeating: "a", count: 9),
            String(repeating: "é", count: 8),
            String(repeating: "é", count: 9),
            String(repeating: "e\u{301}", count: 8),
            String(repeating: "\r\n", count: 8),
            String(repeating: "🏃‍♀️", count: 8),
            String(repeating: "🏃‍♀️", count: 9),
            "",
        ]
    )
    func liveMarkdownLimitMatchesCharacterCount(content: String) {
        #expect(AIStreamMarkdownAccumulator.fitsLiveMarkdownLimit(content, limit: 8) == (content.count <= 8))
    }

    @Test("Ignores duplicate content updates")
    func ignoresDuplicateUpdates() {
        var accumulator = AIStreamMarkdownAccumulator()

        let firstDocument = accumulator.ingest(fullContent: "Hello **world**")
        #expect(firstDocument != nil)

        let duplicateDocument = accumulator.ingest(fullContent: "Hello **world**")
        #expect(duplicateDocument == nil)
    }

    @Test(
        "Canonical duplicates stay ignored while strict UTF-8 appends always update",
        arguments: [
            ("\u{212A}", "K", false),
            ("\u{E9}", "e\u{301}", false),
            ("e", "e\u{301}", true),
            ("Hello", "Hello world", true)
        ]
    )
    func canonicalDuplicatesAndStrictAppends(previous: String, next: String, expectsDocument: Bool) {
        var accumulator = AIStreamMarkdownAccumulator()
        _ = accumulator.ingest(fullContent: previous)

        #expect((accumulator.ingest(fullContent: next) != nil) == expectsDocument)
    }

    @Test("Resets parser when stream content diverges from previous prefix")
    func resetsWhenContentDiverges() throws {
        var accumulator = AIStreamMarkdownAccumulator()

        _ = accumulator.ingest(fullContent: "Hello **wor")
        _ = accumulator.ingest(fullContent: "Completely _different_ content")

        let incrementalFinal = accumulator.finalize()
        let incrementalRendered = AIChatMarkdown.renderAttributedString(from: incrementalFinal)

        let expectedDocument = try AIChatMarkdown.parseDocument(from: "Completely _different_ content")
        let expectedRendered = AIChatMarkdown.renderAttributedString(from: expectedDocument)

        // Scalars, not `String ==`: Swift string equality is canonical equivalence, so a rendering
        // that swapped one Unicode representation for the other would still compare equal.
        #expect(
            Array(String(incrementalRendered.characters).unicodeScalars)
                == Array(String(expectedRendered.characters).unicodeScalars)
        )
    }

    @Test("Preserves Unicode sequences whose grapheme boundary changes while streaming")
    func preservesUnicodeBoundaryExtensions() throws {
        let streams = [
            ["e", "e\u{301}", "e\u{301}lan"],
            ["❤", "❤️", "❤️ done"],
            ["🇺", "🇺🇸", "🇺🇸 route"],
            ["👩", "👩‍", "👩‍💻", "👩‍💻 plan"]
        ]

        for stream in streams {
            var accumulator = AIStreamMarkdownAccumulator()
            for snapshot in stream {
                _ = accumulator.ingest(fullContent: snapshot)
            }

            let incrementalRendered = AIChatMarkdown.renderAttributedString(from: accumulator.finalize())
            let expectedDocument = try AIChatMarkdown.parseDocument(from: #require(stream.last))
            let expectedRendered = AIChatMarkdown.renderAttributedString(from: expectedDocument)

            // Scalars, not `String ==`: Swift string equality is canonical equivalence, so a rendering
            // that swapped one Unicode representation for the other would still compare equal.
            #expect(
                Array(String(incrementalRendered.characters).unicodeScalars)
                    == Array(String(expectedRendered.characters).unicodeScalars)
            )
        }
    }

    @Test("Resets safely when a canonical-equivalent prefix changes UTF-8 representation")
    func resetsForCanonicalEquivalentUTF8Rewrite() throws {
        var accumulator = AIStreamMarkdownAccumulator()

        _ = accumulator.ingest(fullContent: "é")
        _ = accumulator.ingest(fullContent: "e\u{301}x")

        let incrementalRendered = AIChatMarkdown.renderAttributedString(from: accumulator.finalize())
        let expectedDocument = try AIChatMarkdown.parseDocument(from: "e\u{301}x")
        let expectedRendered = AIChatMarkdown.renderAttributedString(from: expectedDocument)

        // Scalars, not `String ==`: Swift string equality is canonical equivalence, so a rendering
        // that swapped one Unicode representation for the other would still compare equal.
        #expect(
            Array(String(incrementalRendered.characters).unicodeScalars)
                == Array(String(expectedRendered.characters).unicodeScalars)
        )
    }

    @Test("Resets safely when an ASCII prefix is canonically equivalent to a multibyte scalar")
    func resetsForASCIIConfusableUTF8Rewrite() throws {
        var accumulator = AIStreamMarkdownAccumulator()

        _ = accumulator.ingest(fullContent: "K")
        _ = accumulator.ingest(fullContent: "Kx")

        let incrementalRendered = AIChatMarkdown.renderAttributedString(from: accumulator.finalize())
        let expectedDocument = try AIChatMarkdown.parseDocument(from: "Kx")
        let expectedRendered = AIChatMarkdown.renderAttributedString(from: expectedDocument)

        // Scalars, not `String ==`: Swift string equality is canonical equivalence, so a rendering
        // that swapped one Unicode representation for the other would still compare equal.
        #expect(
            Array(String(incrementalRendered.characters).unicodeScalars)
                == Array(String(expectedRendered.characters).unicodeScalars)
        )
    }
}
