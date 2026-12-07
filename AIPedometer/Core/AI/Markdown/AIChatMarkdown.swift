import SwiftUI

/// Markdown configuration for AI chat rendering (iOS-only).
///
/// Goals:
/// - Fast incremental rendering for streaming content
/// - Safe defaults (no raw HTML blocks/spans)
/// - Visual consistency with DesignTokens
enum AIChatMarkdown {
    static let parseOptions: ParseOptions = [
        .noHTMLBlocks,
        .noHTMLSpans
    ]

    static let style: MarkdownStyle = MarkdownStyle(
        baseFont: DesignTokens.Typography.subheadline,
        textColor: DesignTokens.Colors.textPrimary
    )

    static func parseDocument(from markdown: String) throws -> MarkdownDocument {
        try MarkdownParser().parse(markdown, options: parseOptions)
    }

    static func makeIncrementalParser(minBufferSize: Int = 32) -> IncrementalMarkdownParser {
        IncrementalMarkdownParser(
            configuration: IncrementalMarkdownParser.Configuration(
                options: parseOptions,
                minBufferSize: minBufferSize
            )
        )
    }

    static func renderAttributedString(from document: MarkdownDocument) -> AttributedString {
        AttributedStringRenderer().render(document, style: style)
    }
}
