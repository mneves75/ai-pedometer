import Foundation
import SwiftUI

struct ParseOptions: OptionSet {
    let rawValue: Int

    static let noHTMLBlocks = ParseOptions(rawValue: 1 << 0)
    static let noHTMLSpans = ParseOptions(rawValue: 1 << 1)
}

struct MarkdownStyle {
    let baseFont: Font
    let textColor: Color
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
    func render(_ document: MarkdownDocument, style: MarkdownStyle) -> AttributedString {
        let sanitized = sanitize(document.source, options: document.options)

        let parsed = (try? AttributedString(
            markdown: sanitized,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .full,
                failurePolicy: .returnPartiallyParsedIfPossible
            )
        )) ?? AttributedString(sanitized)

        var result = parsed
        if !result.characters.isEmpty {
            let range = result.startIndex..<result.endIndex
            result[range].font = style.baseFont
            result[range].foregroundColor = style.textColor
        }
        return result
    }

    /// Linear-time stripper matching `<!--...-->` comments and `</?[A-Za-z][A-Za-z0-9-]*(?:\s[^>]*)?/?>` tags
    /// without quadratic regex backtracking on unclosed `<` sequences.
    private func sanitize(_ markdown: String, options: ParseOptions) -> String {
        guard (options.contains(.noHTMLBlocks) || options.contains(.noHTMLSpans)),
              markdown.utf8.contains(UInt8(ascii: "<"))
        else {
            return markdown
        }

        let bytes = Array(markdown.utf8)
        var output = [UInt8]()
        output.reserveCapacity(bytes.count)

        var index = 0
        var copiedUpTo = 0
        var noMoreComments = false
        var noMoreClosingAngles = false

        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "<") else {
                index += 1
                continue
            }

            if let afterComment = matchHTMLComment(bytes, from: index, noMoreComments: &noMoreComments) {
                output.append(contentsOf: bytes[copiedUpTo..<index])
                index = afterComment
                copiedUpTo = afterComment
                continue
            }

            if let afterTag = matchHTMLTag(bytes, from: index, noMoreClosingAngles: &noMoreClosingAngles) {
                output.append(contentsOf: bytes[copiedUpTo..<index])
                index = afterTag
                copiedUpTo = afterTag
                continue
            }

            index += 1
        }

        if copiedUpTo == 0 {
            return markdown
        }
        output.append(contentsOf: bytes[copiedUpTo..<bytes.count])
        return String(decoding: output, as: UTF8.self)
    }

    private func matchHTMLComment(_ bytes: [UInt8], from start: Int, noMoreComments: inout Bool) -> Int? {
        guard !noMoreComments, start + 3 < bytes.count else { return nil }
        guard bytes[start + 1] == UInt8(ascii: "!"),
              bytes[start + 2] == UInt8(ascii: "-"),
              bytes[start + 3] == UInt8(ascii: "-")
        else {
            return nil
        }

        var cursor = start + 4
        while cursor + 2 < bytes.count {
            if bytes[cursor] == UInt8(ascii: "-"),
               bytes[cursor + 1] == UInt8(ascii: "-"),
               bytes[cursor + 2] == UInt8(ascii: ">") {
                return cursor + 3
            }
            cursor += 1
        }
        noMoreComments = true
        return nil
    }

    private func matchHTMLTag(_ bytes: [UInt8], from start: Int, noMoreClosingAngles: inout Bool) -> Int? {
        var cursor = start + 1
        guard cursor < bytes.count else { return nil }
        if bytes[cursor] == UInt8(ascii: "/") {
            cursor += 1
        }
        guard cursor < bytes.count, isASCIIAlpha(bytes[cursor]) else { return nil }
        cursor += 1

        while cursor < bytes.count, isTagNameByte(bytes[cursor]) {
            cursor += 1
        }
        guard cursor < bytes.count else { return nil }

        let next = bytes[cursor]
        if next == UInt8(ascii: ">") {
            return cursor + 1
        }
        if next == UInt8(ascii: "/") {
            return (cursor + 1 < bytes.count && bytes[cursor + 1] == UInt8(ascii: ">")) ? cursor + 2 : nil
        }
        guard isASCIIWhitespace(next) else { return nil }
        guard !noMoreClosingAngles else { return nil }

        while cursor < bytes.count {
            if bytes[cursor] == UInt8(ascii: ">") {
                return cursor + 1
            }
            cursor += 1
        }
        noMoreClosingAngles = true
        return nil
    }

    private func isASCIIAlpha(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    private func isTagNameByte(_ byte: UInt8) -> Bool {
        isASCIIAlpha(byte) || (byte >= 0x30 && byte <= 0x39) || byte == UInt8(ascii: "-")
    }

    private func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0B || byte == 0x0C
    }
}
