import Foundation
import Darwin

/// Link safety policy for AI-rendered Markdown.
///
/// We intentionally restrict URL schemes to reduce the blast radius of model-generated links. Plain HTTP is
/// rejected too: model output is untrusted, and an unencrypted link can be downgraded or rewritten in transit.
enum AIChatLinkPolicy {
    static let maxURLLength = 2_048

    static func isAllowed(_ url: URL) -> Bool {
        let raw = url.absoluteString
        guard raw.utf8.count <= maxURLLength else { return false }
        guard !containsUnsafeCharacters(raw) else { return false }

        guard let scheme = url.scheme?.lowercased() else { return false }
        guard scheme == "https" else { return false }

        // Reject malformed "http:foo" shapes, percent-encoded host differentials, and credentialed URLs.
        guard let encodedHost = url.host(percentEncoded: true),
              !encodedHost.isEmpty,
              let host = url.host(percentEncoded: false),
              encodedHost == host
        else {
            return false
        }
        guard url.user == nil, url.password == nil else { return false }
        guard hasValidPublicDomainStructure(host) else { return false }
        guard !isLocalHost(host) else { return false }
        guard !isObfuscatedNumericHost(host) else { return false }
        guard !isLiteralIPAddress(host) else { return false }

        return true
    }

    private static func containsUnsafeCharacters(_ raw: String) -> Bool {
        let hasRawUnsafe = raw.unicodeScalars.contains { scalar in
            scalar == "\\"
                || scalar.properties.isWhitespace
                || isControlOrBiDi(scalar)
        }
        if hasRawUnsafe { return true }

        // Fail closed when percent-decoding fails so undecodable sequences never bypass control/BiDi checks.
        guard let decoded = raw.removingPercentEncoding else { return true }
        return decoded.unicodeScalars.contains(where: isControlOrBiDi)
    }

    private static func isControlOrBiDi(_ scalar: UnicodeScalar) -> Bool {
        if scalar.value < 0x20 || scalar.value == 0x7F {
            return true
        }
        switch scalar.value {
        case 0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x2069:
            return true
        default:
            return false
        }
    }

    private static func hasValidPublicDomainStructure(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(".") else { return false }
        let withoutTrailingDot = trimmed.hasSuffix(".") ? String(trimmed.dropLast()) : trimmed
        guard withoutTrailingDot.contains(".") else { return false }
        let labels = withoutTrailingDot.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { !$0.isEmpty }
    }

    private static func isLocalHost(_ host: String) -> Bool {
        let normalized = normalizeHost(host)
        return normalized == "localhost"
            || normalized.hasSuffix(".localhost")
            || normalized == "127.0.0.1"
            || normalized == "::1"
            || normalized.hasSuffix(".local")
            || normalized.hasSuffix(".internal")
            || normalized.hasSuffix(".lan")
            || normalized.hasSuffix(".home")
            || normalized.hasSuffix(".home.arpa")
    }

    private static func isObfuscatedNumericHost(_ host: String) -> Bool {
        let normalized = normalizeHost(host)

        if normalized.hasPrefix("0x") {
            return true
        }

        // Catch legacy and mixed-radix IPv4 literals (e.g. 127.0.0.0x1, 127.0x1, 10.0x1, 0177.0.0.1, 2130706433).
        var addr4 = in_addr()
        if normalized.withCString({ inet_aton($0, &addr4) }) != 0 {
            return true
        }

        let allowed = CharacterSet(charactersIn: "0123456789.")
        let isNumericLike = normalized.unicodeScalars.allSatisfy { allowed.contains($0) }
        guard isNumericLike else { return false }

        return parseIPv4Octets(normalized) == nil
    }

    private static func isLiteralIPAddress(_ host: String) -> Bool {
        let normalized = normalizeHost(host)

        if parseIPv4Octets(normalized) != nil {
            return true
        }

        var addr6 = in6_addr()
        let ipv6WithoutZone = normalized.split(separator: "%", maxSplits: 1).first.map(String.init) ?? normalized
        return ipv6WithoutZone.withCString { inet_pton(AF_INET6, $0, &addr6) } == 1
    }

    private static func parseIPv4Octets(_ host: String) -> (UInt8, UInt8, UInt8, UInt8)? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }

        var octets: [UInt8] = []
        octets.reserveCapacity(4)

        for part in parts {
            guard !part.isEmpty else { return nil }
            guard part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            // Reject ambiguous forms that some parsers interpret as octal.
            guard !(part.count > 1 && part.first == "0") else { return nil }
            guard let value = UInt8(part) else { return nil }
            octets.append(value)
        }

        return (octets[0], octets[1], octets[2], octets[3])
    }

    private static func normalizeHost(_ host: String) -> String {
        host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
    }
}

struct AIChatPendingLink: Equatable {
    let url: URL
    let host: String
}

struct AIChatLinkConfirmation {
    private(set) var pendingLink: AIChatPendingLink?

    @discardableResult
    mutating func request(_ url: URL) -> Bool {
        guard AIChatLinkPolicy.isAllowed(url), let host = url.host else {
            pendingLink = nil
            return false
        }

        pendingLink = AIChatPendingLink(
            url: url,
            host: host.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        )
        return true
    }

    mutating func confirm() -> URL? {
        defer { pendingLink = nil }
        return pendingLink?.url
    }

    mutating func cancel() {
        pendingLink = nil
    }
}
