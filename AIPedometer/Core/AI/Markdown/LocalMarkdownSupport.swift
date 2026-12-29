import Foundation
import SwiftUI

struct MarkdownStyle {
    let baseFont: Font
    let textColor: Color
}

struct MarkdownDocument: Equatable, Sendable {
    let source: String
}

struct AttributedStringRenderer {
    func render(_ document: MarkdownDocument, style: MarkdownStyle) -> AttributedString {
        if isPlainProse(document.source) {
            var plain = AttributedString(document.source)
            if !plain.characters.isEmpty {
                let range = plain.startIndex..<plain.endIndex
                plain[range].font = style.baseFont
                plain[range].foregroundColor = style.textColor
                plain[range].presentationIntent = PresentationIntent(.paragraph, identity: 1)
            }
            return plain
        }

        let sanitized = sanitize(document.source)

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

    /// Linear UTF-8 check for single-line plain prose that cannot contain Markdown, HTML, entities,
    /// autolinks, smart-punctuation triggers, or list markers. Allows a single internal `-` between
    /// ASCII alphanumerics so hyphenated words like `4-day` bypass `cmark-gfm`.
    private func isPlainProse(_ text: String) -> Bool {
        let utf8 = text.utf8
        guard !utf8.isEmpty else { return true }
        guard utf8.first != 0x20, utf8.last != 0x20 else { return false }
        var previous: UInt8?
        var prev2: UInt8?
        var prev3: UInt8?
        var leadingDigits = true
        var index = utf8.startIndex
        while index < utf8.endIndex {
            let byte = utf8[index]
            let nextIndex = utf8.index(after: index)
            let next: UInt8? = nextIndex < utf8.endIndex ? utf8[nextIndex] : nil

            if byte < 0x20 || byte == 0x7F {
                return false
            }
            if byte < 0x80 {
                switch byte {
                case UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "*"), UInt8(ascii: "_"),
                     UInt8(ascii: "`"), UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "("),
                     UInt8(ascii: ")"), UInt8(ascii: "~"), UInt8(ascii: "\\"), UInt8(ascii: "#"),
                     UInt8(ascii: "|"), UInt8(ascii: "&"), UInt8(ascii: ":"), UInt8(ascii: "@"),
                     UInt8(ascii: "!"), UInt8(ascii: "="), UInt8(ascii: "+"), UInt8(ascii: "{"),
                     UInt8(ascii: "}"), UInt8(ascii: "^"), UInt8(ascii: "\""), UInt8(ascii: "'"),
                     UInt8(ascii: "/"):
                    return false
                case UInt8(ascii: "-"):
                    // Permit only a single internal hyphen between alphanumerics (e.g., "4-day").
                    guard let previous, let next,
                          isASCIIAlphanumeric(previous), isASCIIAlphanumeric(next) else {
                        return false
                    }
                case UInt8(ascii: "."):
                    // Reject ordered-list prefixes ("1. "), ellipses (".."), and domains ("a.co", "www.123", "www.例子.测试").
                    if leadingDigits && previous != nil { return false }
                    if next == UInt8(ascii: ".") { return false }
                    if let next, isASCIIAlpha(next) || next >= 0x80 { return false }
                    if let p3 = prev3, let p2 = prev2, let p1 = previous,
                       (p3 | 0x20) == UInt8(ascii: "w"),
                       (p2 | 0x20) == UInt8(ascii: "w"),
                       (p1 | 0x20) == UInt8(ascii: "w") {
                        return false
                    }
                default:
                    if leadingDigits && !isASCIIDigit(byte) {
                        leadingDigits = false
                    }
                }
            } else {
                leadingDigits = false
            }

            prev3 = prev2
            prev2 = previous
            previous = byte
            index = nextIndex
        }
        return true
    }

    /// Linear-time stripper matching `<!--...-->` comments and `</?[A-Za-z][A-Za-z0-9-]*(?:\s[^>]*)?/?>` tags
    /// without quadratic regex backtracking on unclosed `<` sequences.
    private func sanitize(_ markdown: String) -> String {
        guard markdown.utf8.contains(UInt8(ascii: "<")) else {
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

    private func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    private func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        isASCIIAlpha(byte) || isASCIIDigit(byte)
    }

    private func isTagNameByte(_ byte: UInt8) -> Bool {
        isASCIIAlphanumeric(byte) || byte == UInt8(ascii: "-")
    }

    private func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0B || byte == 0x0C
    }
}
