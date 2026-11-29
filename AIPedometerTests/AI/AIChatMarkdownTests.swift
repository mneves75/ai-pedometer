import Foundation
import Testing

@testable import AIPedometer

@Suite("AIChatMarkdown Tests")
struct AIChatMarkdownTests {
    @Test("Strips raw HTML tags without mangling angle-bracket comparisons in coaching prose")
    func disablesRawHTMLWithoutManglingComparisons() throws {
        let htmlDoc = try AIChatMarkdown.parseDocument(
            from: #"Hello <script>alert(1)</script> world <a href="https://evil.test">tap</a><!-- secret -->"#
        )
        let htmlRendered = String(AIChatMarkdown.renderAttributedString(from: htmlDoc).characters)
        #expect(!htmlRendered.contains("<script>"))
        #expect(!htmlRendered.contains("</script>"))
        #expect(!htmlRendered.contains("<a "))
        #expect(!htmlRendered.contains("<!--"))
        #expect(htmlRendered.contains("Hello"))
        #expect(htmlRendered.contains("world"))

        let prose = "If steps < 5,000 and > 2,000, add a short walk."
        let proseDoc = try AIChatMarkdown.parseDocument(from: prose)
        let proseRendered = String(AIChatMarkdown.renderAttributedString(from: proseDoc).characters)
        #expect(proseRendered.contains("< 5,000 and > 2,000"))
    }

    @Test("Incremental streaming render matches full render (plain text + links)")
    func incrementalRenderMatchesFullRender() throws {
        let full = """
        Hello **world**

        - item 1
        - item 2

        `code`

        [link](https://example.com)
        """

        var accumulator = AIStreamMarkdownAccumulator()

        let chunks = [
            "Hello **w",
            "Hello **world**\n\n- item 1",
            "Hello **world**\n\n- item 1\n- item 2\n\n`code`",
            full
        ]

        for chunk in chunks {
            _ = accumulator.ingest(fullContent: chunk)
        }

        let incrementalDoc = accumulator.finalize()
        let incrementalAttr = AIChatMarkdown.renderAttributedString(from: incrementalDoc)

        let fullDoc = try AIChatMarkdown.parseDocument(from: full)
        let fullAttr = AIChatMarkdown.renderAttributedString(from: fullDoc)

        #expect(String(incrementalAttr.characters) == String(fullAttr.characters))
        #expect(linkCount(incrementalAttr) == linkCount(fullAttr))
        #expect(linkCount(fullAttr) >= 1)
    }

    @Test("Incremental prefix-cached streaming renderer produces exact AttributedString equality across paragraphs, lists, and fallback constructs")
    func incrementalPrefixCacheMatchesFullRenderExactly() throws {
        let paragraphAndList = String(
            repeating: "Caminhe **10 minutos** após o almoço — ótimo ritmo, coração saudável.\n- Hidratação é essencial.\n",
            count: 8
        )
        let paragraphsWithBlankLines = """
        First **paragraph** with `inline code` and a [link](https://example.com).

        Second paragraph with *emphasis* and pt-BR accents: coração, saúde, caminhada.

        - Bullet one with **bold**
        - Bullet two with `code`
        - Bullet three

        Final paragraph after the list with extra text to cross the incremental threshold cleanly.
        """
        let withCodeFenceFallback = paragraphsWithBlankLines + "\n\n```swift\nlet steps = 10_000\n```\n\nDone."

        for corpus in [paragraphAndList, paragraphsWithBlankLines, withCodeFenceFallback] {
            let chars = Array(corpus)
            let steps = 20
            for step in 1...steps {
                let end = chars.count * step / steps
                let prefix = String(chars[0..<end])
                let doc = try AIChatMarkdown.parseDocument(from: prefix)
                let rendered = AIChatMarkdown.renderAttributedString(from: doc)
                let expected = AttributedStringRenderer().renderUncached(doc, style: AIChatMarkdown.style)
                #expect(rendered == expected)
            }
        }
    }

    private func linkCount(_ attributed: AttributedString) -> Int {
        var count = 0
        for run in attributed.runs {
            if run.link != nil {
                count += 1
            }
        }
        return count
    }
}
