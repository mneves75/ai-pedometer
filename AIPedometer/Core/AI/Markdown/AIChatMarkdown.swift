import SwiftUI

/// Markdown configuration for AI chat rendering (iOS-only).
///
/// Goals:
/// - Safe defaults (no raw HTML blocks/spans)
/// - Visual consistency with DesignTokens
enum AIChatMarkdown {
    static let style: MarkdownStyle = MarkdownStyle(
        baseFont: DesignTokens.Typography.subheadline,
        textColor: DesignTokens.Colors.textPrimary
    )

    static func parseDocument(from markdown: String) throws -> MarkdownDocument {
        MarkdownDocument(source: markdown)
    }

    static func renderAttributedString(from document: MarkdownDocument) -> AttributedString {
        AttributedStringRenderer().render(document, style: style)
    }

    /// Whether a streamed snapshot is short enough, in characters, to keep rendering live.
    ///
    /// A character holds at least one Unicode scalar and a scalar at least one UTF-8 byte, so a
    /// byte count (O(1) for native strings) or a scalar count (no grapheme breaking) within the
    /// limit settles the check before the grapheme count runs.
    static func fitsLiveMarkdownLimit(_ content: String, limit: Int) -> Bool {
        content.utf8.count <= limit
            || content.unicodeScalars.count <= limit
            || content.count <= limit
    }
}
