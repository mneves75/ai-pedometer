import Foundation
import os
import SwiftUI

struct ParseOptions: OptionSet {
    let rawValue: Int

    static let gfmSubset = ParseOptions(rawValue: 1 << 0)
    static let hardSoftBreaks = ParseOptions(rawValue: 1 << 1)
    static let noHTMLBlocks = ParseOptions(rawValue: 1 << 2)
    static let noHTMLSpans = ParseOptions(rawValue: 1 << 3)
}

struct MarkdownStyle {
    let baseFont: Font
    let codeFont: Font
    let headingFonts: [Font]
    let linkColor: Color
    let textColor: Color
    let codeTextColor: Color
    let codeBackgroundColor: Color
    let quoteStripeColor: Color
    let blockSpacing: CGFloat
    let listIndent: CGFloat
}

struct MarkdownDocument: Equatable, Sendable {
    fileprivate let source: String
    fileprivate let options: ParseOptions
}

struct MarkdownParser {
    func parse(_ markdown: String, options: ParseOptions) throws -> MarkdownDocument {
        MarkdownDocument(source: markdown, options: options)
    }
}

struct IncrementalMarkdownParser {
    struct Configuration {
        let options: ParseOptions
        let minBufferSize: Int
    }

    private let configuration: Configuration
    private var buffer = ""

    init(configuration: Configuration) {
        self.configuration = configuration
        self.buffer.reserveCapacity(max(configuration.minBufferSize, 0))
    }

    mutating func append(_ fragment: String) -> MarkdownDocument {
        buffer.append(fragment)
        return MarkdownDocument(source: buffer, options: configuration.options)
    }

    mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    mutating func finalize() -> MarkdownDocument {
        MarkdownDocument(source: buffer, options: configuration.options)
    }
}

struct AttributedStringRenderer {
    private struct StreamRenderCache: @unchecked Sendable {
        var optionsRawValue: Int = 0
        var baseFont: Font?
        var textColor: Color?
        var committedPrefix: String = ""
        var committedAttributed: AttributedString = AttributedString()
        var maxIdentity: Int = 0
        var openUnorderedListIdentity: Int?
        var openUnorderedListOrdinal: Int = 0
    }

    private static let streamCache = OSAllocatedUnfairLock(initialState: StreamRenderCache())

    private static let parsingOptions = AttributedString.MarkdownParsingOptions(
        interpretedSyntax: .full,
        failurePolicy: .returnPartiallyParsedIfPossible
    )

    func render(_ document: MarkdownDocument, style: MarkdownStyle) -> AttributedString {
        let sanitized = sanitize(document.source, options: document.options)

        if let incremental = renderIncrementallyIfEligible(
            sanitized: sanitized,
            optionsRawValue: document.options.rawValue,
            style: style
        ) {
            return incremental
        }

        return renderFull(sanitized, style: style)
    }

    func renderUncached(_ document: MarkdownDocument, style: MarkdownStyle) -> AttributedString {
        let sanitized = sanitize(document.source, options: document.options)
        return renderFull(sanitized, style: style)
    }

    private func renderFull(_ markdown: String, style: MarkdownStyle) -> AttributedString {
        let parsed = (try? AttributedString(
            markdown: markdown,
            options: Self.parsingOptions
        )) ?? AttributedString(markdown)

        var result = parsed
        if !result.characters.isEmpty {
            let range = result.startIndex..<result.endIndex
            result[range].font = style.baseFont
            result[range].foregroundColor = style.textColor
        }
        return result
    }

    private func renderIncrementallyIfEligible(
        sanitized: String,
        optionsRawValue: Int,
        style: MarkdownStyle
    ) -> AttributedString? {
        let totalBytes = sanitized.utf8.count
        guard totalBytes >= 128 else { return nil }

        let snapshot = Self.streamCache.withLock { $0 }
        let committedBytes = snapshot.committedPrefix.utf8.count
        let cacheMatches = committedBytes > 0
            && snapshot.optionsRawValue == optionsRawValue
            && snapshot.baseFont == style.baseFont
            && snapshot.textColor == style.textColor
            && totalBytes > committedBytes
            && Self.hasUTF8Prefix(sanitized, prefix: snapshot.committedPrefix)

        if cacheMatches {
            let committedIndex = sanitized.utf8.index(sanitized.startIndex, offsetBy: committedBytes)
            let suffix = sanitized[committedIndex...]
            guard Self.isSafeForIncrementalSplit(suffix) else { return nil }

            let newSplitOffset = Self.lastSafeCommitBoundary(in: sanitized, minOffset: committedBytes)
            var committedAttr = snapshot.committedAttributed
            var maxID = snapshot.maxIdentity
            var listID = snapshot.openUnorderedListIdentity
            var listOrdinal = snapshot.openUnorderedListOrdinal
            var effectiveSplitOffset = committedBytes

            if newSplitOffset > committedBytes {
                let splitIndex = sanitized.utf8.index(sanitized.startIndex, offsetBy: newSplitOffset)
                let delta = String(sanitized[committedIndex..<splitIndex])
                let deltaAttr = renderFull(delta, style: style)
                let continuesList = listID != nil && delta.hasPrefix("- ")
                let rebased = Self.rebase(
                    deltaAttr,
                    idOffset: maxID,
                    incomingListID: continuesList ? listID : nil,
                    incomingOrdinal: continuesList ? listOrdinal : 0
                )
                committedAttr.append(rebased.attributed)
                maxID = rebased.maxIdentity
                if Self.endsWithBlankLine(sanitized, upToUTF8Offset: newSplitOffset) {
                    listID = nil
                    listOrdinal = 0
                } else {
                    listID = rebased.trailingUnorderedListID
                    listOrdinal = rebased.trailingUnorderedListOrdinal
                }
                effectiveSplitOffset = newSplitOffset

                let updatedCommitted = String(sanitized[..<splitIndex])
                let nextState = StreamRenderCache(
                    optionsRawValue: optionsRawValue,
                    baseFont: style.baseFont,
                    textColor: style.textColor,
                    committedPrefix: updatedCommitted,
                    committedAttributed: committedAttr,
                    maxIdentity: maxID,
                    openUnorderedListIdentity: listID,
                    openUnorderedListOrdinal: listOrdinal
                )
                Self.streamCache.withLock { $0 = nextState }
            }

            let tailIndex = sanitized.utf8.index(sanitized.startIndex, offsetBy: effectiveSplitOffset)
            let tail = String(sanitized[tailIndex...])
            guard !tail.isEmpty else { return committedAttr }
            let tailAttr = renderFull(tail, style: style)
            let continuesList = listID != nil && tail.hasPrefix("- ")
            let rebasedTail = Self.rebase(
                tailAttr,
                idOffset: maxID,
                incomingListID: continuesList ? listID : nil,
                incomingOrdinal: continuesList ? listOrdinal : 0
            )
            var result = committedAttr
            result.append(rebasedTail.attributed)
            return result
        }

        // Seed cache on a fresh stream if the document has a safe block boundary.
        guard Self.isSafeForIncrementalSplit(sanitized[...]) else { return nil }
        let splitOffset = Self.lastSafeCommitBoundary(in: sanitized, minOffset: 0)
        guard splitOffset > 0, splitOffset < totalBytes else { return nil }

        let splitIndex = sanitized.utf8.index(sanitized.startIndex, offsetBy: splitOffset)
        let prefix = String(sanitized[..<splitIndex])
        let prefixAttr = renderFull(prefix, style: style)
        let stats = Self.inspectIntents(prefixAttr)
        let trailingBlank = Self.endsWithBlankLine(sanitized, upToUTF8Offset: splitOffset)
        let listID = trailingBlank ? nil : stats.trailingUnorderedListID
        let listOrdinal = trailingBlank ? 0 : stats.trailingUnorderedListOrdinal

        let seeded = StreamRenderCache(
            optionsRawValue: optionsRawValue,
            baseFont: style.baseFont,
            textColor: style.textColor,
            committedPrefix: prefix,
            committedAttributed: prefixAttr,
            maxIdentity: stats.maxIdentity,
            openUnorderedListIdentity: listID,
            openUnorderedListOrdinal: listOrdinal
        )
        Self.streamCache.withLock { $0 = seeded }

        let tail = String(sanitized[splitIndex...])
        let tailAttr = renderFull(tail, style: style)
        let continuesList = listID != nil && tail.hasPrefix("- ")
        let rebasedTail = Self.rebase(
            tailAttr,
            idOffset: stats.maxIdentity,
            incomingListID: continuesList ? listID : nil,
            incomingOrdinal: continuesList ? listOrdinal : 0
        )
        var result = prefixAttr
        result.append(rebasedTail.attributed)
        return result
    }

    private static func hasUTF8Prefix(_ string: String, prefix: String) -> Bool {
        let prefixCount = prefix.utf8.count
        guard string.utf8.count >= prefixCount else { return false }
        var copyS = string
        var copyP = prefix
        return copyS.withUTF8 { sBuf in
            copyP.withUTF8 { pBuf in
                guard let sBase = sBuf.baseAddress, let pBase = pBuf.baseAddress else { return prefixCount == 0 }
                return memcmp(sBase, pBase, prefixCount) == 0
            }
        }
    }

    /// Rejects constructs that can introduce cross-block CommonMark dependencies (fenced code blocks,
    /// blockquotes, indented code/nested lists, Setext underlines, thematic breaks, ordered/alt lists,
    /// reference link definitions, or CRLF).
    private static func isSafeForIncrementalSplit(_ slice: Substring) -> Bool {
        let utf8 = slice.utf8
        let end = utf8.endIndex
        var cursor = utf8.startIndex
        var atLineStart = true

        while cursor < end {
            let b = utf8[cursor]
            if b == 0x0D { return false } // '\r'
            if atLineStart {
                atLineStart = false
                switch b {
                case 0x0A: // empty line
                    atLineStart = true
                    cursor = utf8.index(after: cursor)
                    continue
                case 0x09, 0x20: // '\t' or leading space (indented code / nested list)
                    return false
                case 0x60, 0x7E, 0x3E, 0x5B, 0x3D, 0x2A, 0x2B, 0x5F: // ` ~ > [ = * + _
                    return false
                case 0x2D: // '-'
                    let next = utf8.index(after: cursor)
                    if next >= end { return false }
                    if utf8[next] != 0x20 { return false } // e.g. '---' or Setext underline
                    // Reject thematic break lines made only of '-' and spaces (e.g. "- - -").
                    var probe = next
                    var sawNonDashSpace = false
                    while probe < end && utf8[probe] != 0x0A {
                        let pb = utf8[probe]
                        if pb != 0x2D && pb != 0x20 {
                            sawNonDashSpace = true
                            break
                        }
                        probe = utf8.index(after: probe)
                    }
                    if !sawNonDashSpace { return false }
                case 0x30...0x39: // potential ordered list ("1. " or "1) ")
                    var probe = utf8.index(after: cursor)
                    while probe < end, utf8[probe] >= 0x30 && utf8[probe] <= 0x39 {
                        probe = utf8.index(after: probe)
                    }
                    if probe < end && (utf8[probe] == 0x2E || utf8[probe] == 0x29) {
                        return false
                    }
                default:
                    break
                }
            } else if b == 0x5D { // ']' followed by ':' could be a reference link definition
                let next = utf8.index(after: cursor)
                if next < end && utf8[next] == 0x3A {
                    return false
                }
            }

            if b == 0x0A {
                atLineStart = true
            }
            cursor = utf8.index(after: cursor)
        }
        return true
    }

    /// Returns the largest safe UTF-8 commit boundary >= `minOffset` and < `totalBytes`.
    /// Valid boundaries: right after `\n\n` (when followed by non-`\n`), or right before a
    /// top-level `- ` line (`\n- `).
    private static func lastSafeCommitBoundary(in string: String, minOffset: Int) -> Int {
        var copy = string
        return copy.withUTF8 { bytes in
            let count = bytes.count
            guard count > minOffset + 2 else { return minOffset }
            var i = count - 1
            while i > minOffset {
                if bytes[i] == 0x0A {
                    // Blank line boundary: "\n\n" followed by non-'\n'
                    if i > 0 && bytes[i - 1] == 0x0A && i + 1 < count && bytes[i + 1] != 0x0A {
                        return i + 1
                    }
                    // Unordered list item boundary: "\n- "
                    if i + 2 < count && bytes[i + 1] == 0x2D && bytes[i + 2] == 0x20 {
                        return i + 1
                    }
                }
                i -= 1
            }
            return minOffset
        }
    }

    private static func endsWithBlankLine(_ string: String, upToUTF8Offset offset: Int) -> Bool {
        guard offset >= 2 else { return false }
        var copy = string
        return copy.withUTF8 { bytes in
            bytes[offset - 1] == 0x0A && bytes[offset - 2] == 0x0A
        }
    }

    private struct IntentStats {
        let maxIdentity: Int
        let trailingUnorderedListID: Int?
        let trailingUnorderedListOrdinal: Int
    }

    private static func inspectIntents(_ attributed: AttributedString) -> IntentStats {
        var maxID = 0
        var lastListID: Int?
        var lastListOrdinal = 0
        for run in attributed.runs {
            guard let intent = run.presentationIntent else { continue }
            var rootListID: Int?
            var itemOrdinal = 0
            for comp in intent.components.reversed() {
                if comp.identity > maxID { maxID = comp.identity }
                if rootListID == nil {
                    if case .unorderedList = comp.kind {
                        rootListID = comp.identity
                    }
                } else if case .listItem(let ord) = comp.kind {
                    itemOrdinal = ord
                }
            }
            if let rootListID {
                lastListID = rootListID
                lastListOrdinal = itemOrdinal
            } else {
                lastListID = nil
                lastListOrdinal = 0
            }
        }
        return IntentStats(
            maxIdentity: maxID,
            trailingUnorderedListID: lastListID,
            trailingUnorderedListOrdinal: lastListOrdinal
        )
    }

    private struct RebaseResult {
        let attributed: AttributedString
        let maxIdentity: Int
        let trailingUnorderedListID: Int?
        let trailingUnorderedListOrdinal: Int
    }

    private static func rebase(
        _ attributed: AttributedString,
        idOffset: Int,
        incomingListID: Int?,
        incomingOrdinal: Int
    ) -> RebaseResult {
        var out = attributed
        var maxID = idOffset
        var nextID = idOffset + 1
        var idMap: [Int: Int] = [:]

        // Only the leading top-level unorderedList (if the chunk opens with one) merges into `incomingListID`.
        var mergeableRawListID: Int?
        if incomingListID != nil, let firstIntent = out.runs.first?.presentationIntent,
           let root = firstIntent.components.last,
           case .unorderedList = root.kind {
            mergeableRawListID = root.identity
        }

        var trailingListID: Int?
        var trailingListOrdinal = 0

        for run in out.runs {
            guard let intent = run.presentationIntent else { continue }
            var parent: PresentationIntent?
            var currentRootListID: Int?
            var currentItemOrdinal = 0
            var mergedThisRun = false

            for comp in intent.components.reversed() {
                let newKind: PresentationIntent.Kind
                let newID: Int

                if parent == nil,
                   case .unorderedList = comp.kind,
                   let incomingListID,
                   comp.identity == mergeableRawListID {
                    newKind = .unorderedList
                    newID = incomingListID
                    currentRootListID = incomingListID
                    mergedThisRun = true
                } else if mergedThisRun,
                          case .listItem(let ord) = comp.kind,
                          parent?.components.first?.kind == .unorderedList {
                    let shifted = ord + incomingOrdinal
                    newKind = .listItem(ordinal: shifted)
                    currentItemOrdinal = shifted
                    if let existing = idMap[comp.identity] {
                        newID = existing
                    } else {
                        newID = nextID
                        idMap[comp.identity] = newID
                        nextID += 1
                    }
                } else {
                    newKind = comp.kind
                    if let existing = idMap[comp.identity] {
                        newID = existing
                    } else {
                        newID = nextID
                        idMap[comp.identity] = newID
                        nextID += 1
                    }
                    if parent == nil, case .unorderedList = comp.kind {
                        currentRootListID = newID
                    } else if currentRootListID != nil, case .listItem(let ord) = comp.kind {
                        currentItemOrdinal = ord
                    }
                }

                if newID > maxID { maxID = newID }
                parent = PresentationIntent(newKind, identity: newID, parent: parent)
            }

            if let rebuilt = parent {
                out[run.range].presentationIntent = rebuilt
            }
            if let currentRootListID {
                trailingListID = currentRootListID
                trailingListOrdinal = currentItemOrdinal
            } else {
                trailingListID = nil
                trailingListOrdinal = 0
            }
        }

        return RebaseResult(
            attributed: out,
            maxIdentity: maxID,
            trailingUnorderedListID: trailingListID,
            trailingUnorderedListOrdinal: trailingListOrdinal
        )
    }

    private func sanitize(_ markdown: String, options: ParseOptions) -> String {
        guard options.contains(.noHTMLBlocks) || options.contains(.noHTMLSpans) else {
            return markdown
        }
        guard markdown.utf8.contains(0x3C) else {
            return markdown
        }

        // Strip actual HTML tags and comments without mangling prose comparisons like "< 5,000 and > 2,000".
        return markdown.replacingOccurrences(
            of: #"</?[A-Za-z][A-Za-z0-9-]*(?:\s[^>]*)?/?>|<!--[\s\S]*?-->"#,
            with: "",
            options: .regularExpression
        )
    }
}
