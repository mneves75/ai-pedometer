import Foundation

/// Applies full streaming snapshots to the local incremental Markdown parser.
struct AIStreamMarkdownAccumulator {
    private var parser: IncrementalMarkdownParser
    private var lastContent: String = ""
    private var lastContentUTF8Count = 0

    init(minBufferSize: Int = 32) {
        self.parser = AIChatMarkdown.makeIncrementalParser(minBufferSize: minBufferSize)
    }

    mutating func reset() {
        lastContent = ""
        lastContentUTF8Count = 0
        parser.reset()
    }

    /// Ingests the latest full content (not a delta) and returns an updated document when needed.
    ///
    /// The stream sometimes re-sends the full prefix (common with streaming LLM APIs).
    /// If the content isn't a strict append of the previous value, we reset and re-parse to recover.
    mutating func ingest(fullContent: String) -> MarkdownDocument? {
        let fullContentUTF8 = fullContent.utf8
        let isStrictUTF8Append = !lastContent.isEmpty
            && fullContentUTF8.count > lastContentUTF8Count
            && fullContentUTF8.withContiguousStorageIfAvailable { fullBuffer in
                lastContent.utf8.withContiguousStorageIfAvailable { lastBuffer in
                    guard let fullBase = fullBuffer.baseAddress, let lastBase = lastBuffer.baseAddress else {
                        return false
                    }
                    return memcmp(fullBase, lastBase, lastBuffer.count) == 0
                } ?? false
            } ?? false

        // Appending bytes appends scalars, and canonical decomposition never removes one, so a
        // strict UTF-8 append is never canonically equal to the previous content. Only the other
        // cases need the O(n) equivalence check.
        if !isStrictUTF8Append, fullContent == lastContent {
            return nil
        }

        let document: MarkdownDocument
        if isStrictUTF8Append {
            let suffix = fullContentUTF8.dropFirst(lastContentUTF8Count)
            let appended = String(decoding: suffix, as: UTF8.self)
            document = parser.append(appended)
        } else {
            parser.reset()
            document = parser.append(fullContent)
        }

        lastContent = fullContent
        lastContentUTF8Count = fullContentUTF8.count
        return document
    }

    mutating func finalize() -> MarkdownDocument {
        parser.finalize()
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
