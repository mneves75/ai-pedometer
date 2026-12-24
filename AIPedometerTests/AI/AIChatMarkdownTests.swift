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

        let prose = "If steps < 5,000 and > 2,000, add a short [walk](https://example.com)."
        let proseDoc = try AIChatMarkdown.parseDocument(from: prose)
        let proseRendered = AIChatMarkdown.renderAttributedString(from: proseDoc)
        #expect(String(proseRendered.characters).contains("< 5,000 and > 2,000, add a short walk."))
        #expect(proseRendered.runs.contains { $0.link != nil })
    }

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
        #expect(AIChatMarkdown.fitsLiveMarkdownLimit(content, limit: 8) == (content.count <= 8))
    }

    @Test("Preserves loose-list ordinals and processing-instruction hyphen semantics under full Markdown parsing")
    func preservesLooseListAndProcessingInstructionSemantics() throws {
        let looseList = "- " + String(repeating: "walk ", count: 30) + "\n\n- second"
        let looseDoc = try AIChatMarkdown.parseDocument(from: looseList)
        let looseRendered = AIChatMarkdown.renderAttributedString(from: looseDoc)
        let lastRunIntent = try #require(looseRendered.runs.last?.presentationIntent)
        let listItemOrdinals = lastRunIntent.components.compactMap { component -> Int? in
            if case .listItem(let ordinal) = component.kind { return ordinal }
            return nil
        }
        #expect(listItemOrdinals == [2])

        let xmlPrefix = "<?xml " + String(repeating: "walk ", count: 30) + "\n\n- second"
        let xmlDoc = try AIChatMarkdown.parseDocument(from: xmlPrefix)
        let xmlRendered = String(AIChatMarkdown.renderAttributedString(from: xmlDoc).characters)
        #expect(xmlRendered.contains("- second"))
    }

    @Test("Linear-time HTML sanitization handles repeated unclosed prefixes without stalling")
    func linearSanitizationHandlesUnclosedPrefixes() throws {
        let unclosedTags = String(repeating: "<a ", count: 5_000)
        let unclosedComments = String(repeating: "<!--", count: 5_000)
        let combined = unclosedTags + unclosedComments + "<div>strip</div>tail"
        let doc = try AIChatMarkdown.parseDocument(from: combined)
        let rendered = String(AIChatMarkdown.renderAttributedString(from: doc).characters)
        #expect(rendered.contains("tail"))
        #expect(!rendered.contains("<div>"))
    }
}
