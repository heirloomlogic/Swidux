//
//  FetchFailureLog.swift
//  Swidux
//
//  The error log for the remote-config channels' failed fetches.
//

package import Foundation
import Synchronization
import os

/// Logs a remote-config channel's failed fetches, skipping repeats of the last one.
///
/// Both remote-config plugins (killswitch, feature flags) keep failing open
/// when a fetch fails: they hold on to what they had. Without a log line, a
/// wrong endpoint URL or an app ID the server doesn't know stays invisible
/// for the life of the build. Each failure is logged at error level with the
/// endpoint and a summary of the error. The log remembers only the last line
/// it wrote, in memory, so a failure identical to it is skipped until a fetch
/// succeeds: an outage with a steady error is logged once per launch instead
/// of on every retry. A different error, or the same one after a success, is
/// logged again. A cancelled fetch isn't logged: it is how an effect ends
/// when its scene goes away.
package final class FetchFailureLog: Sendable {
    private let channel: String
    private let logger: Logger
    private let last = Mutex<String?>(nil)

    /// - Parameters:
    ///   - channel: How the line names the channel, such as `"Killswitch"`.
    ///   - category: The `os.Logger` category under the `swidux` subsystem.
    package init(channel: String, category: String) {
        self.channel = channel
        self.logger = Logger(subsystem: "swidux", category: category)
    }

    /// The line most recently logged since the last success, or `nil`.
    package var lastLogged: String? {
        last.withLock { $0 }
    }

    /// Logs a failed fetch unless it was a cancellation or repeats the last
    /// failure logged.
    ///
    /// - Parameters:
    ///   - error: What the fetch threw.
    ///   - endpoint: Where the fetch went, when the service knows. Logged
    ///     without its query, fragment, or credentials.
    /// - Returns: The line logged, or `nil` if nothing was.
    @discardableResult
    package func failed(_ error: any Error, endpoint: URL?) -> String? {
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            return nil
        }
        let source = endpoint.map { " from \(Self.loggable($0))" } ?? ""
        let line = """
            \(channel) fetch\(source) failed: \(Self.summary(of: error)). \
            The plugin keeps the config it already had, if any.
            """
        let isNew = last.withLock { last in
            guard last != line else { return false }
            last = line
            return true
        }
        guard isNew else { return nil }
        logger.error("\(line, privacy: .public)")
        return line
    }

    /// Records a successful fetch, so the next failure is logged even if it
    /// matches the last one.
    package func succeeded() {
        last.withLock { $0 = nil }
    }

    /// `url` without its query, fragment, user, or password, which are the
    /// usual places for a token. A token embedded in the path is not removed.
    package static func loggable(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "(unparseable URL)"
        }
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.string ?? "(unparseable URL)"
    }

    /// A one-line description of `error` that names the cause without exposing
    /// `NSError.userInfo` (which can hold failing URLs, queries, or credentials)
    /// or multi-line / control-character log injections.
    ///
    /// A decoding failure reports its key path and reason; the stock
    /// `localizedDescription` says only that the data isn't in the correct
    /// format. A `URLError` reports its message and code; its `description`
    /// includes the failing URL, query and all. Any other error reports only its
    /// domain and code (`"<domain> error <code>"`).
    package static func summary(of error: any Error) -> String {
        let raw: String
        if let error = error as? DecodingError {
            let context: DecodingError.Context
            switch error {
            case .typeMismatch(_, let found), .valueNotFound(_, let found), .keyNotFound(_, let found),
                .dataCorrupted(let found):
                context = found
                let path = context.codingPath.map(\.stringValue).joined(separator: ".")
                raw = "decoding failed\(path.isEmpty ? "" : " at \(path)"): \(context.debugDescription)"
            @unknown default:
                raw = error.localizedDescription
            }
        } else if let error = error as? URLError {
            raw = "\(error.localizedDescription) (URLError \(error.code.rawValue))"
        } else if let localized = error as? any LocalizedError,
            let description = localized.errorDescription,
            !description.isEmpty
        {
            raw = description
        } else {
            let nsError = error as NSError
            raw = "\(nsError.domain) error \(nsError.code)"
        }
        return sanitize(scrubEmbeddedURLs(in: raw))
    }

    /// Redacts query, fragment, user, and password from any embedded HTTP(S) URL
    /// inside an error description (for example `LocalizedError` or `URLError`
    /// strings built by custom URL protocols or proxies).
    private static func scrubEmbeddedURLs(in text: String) -> String {
        let scalars = text.unicodeScalars
        var result = String.UnicodeScalarView()
        result.reserveCapacity(min(scalars.count, maxSanitizedScalars + 1))
        var cursor = scalars.startIndex
        while cursor < scalars.endIndex, result.count <= maxSanitizedScalars {
            let remainingBudget = (maxSanitizedScalars + 1) - result.count
            guard
                let scheme = nextHTTPOrHTTPSScheme(
                    in: scalars,
                    from: cursor,
                    maxPrefixScalars: remainingBudget
                )
            else {
                let tailPrefix = scalars[cursor...].prefix(remainingBudget)
                result.append(contentsOf: tailPrefix)
                break
            }
            result.append(contentsOf: scalars[cursor..<scheme.lowerBound])
            if result.count > maxSanitizedScalars {
                break
            }
            var urlEnd = scheme.upperBound
            var openBrackets = 0
            var closeBrackets = 0
            var inQueryOrFragment = false
            var seenPathSlash = false
            var inUserinfoPassword = false
            var seenAuthorityColon = false
            var prevScalar: Unicode.Scalar?
            while urlEnd < scalars.endIndex {
                let scalar = scalars[urlEnd]
                if scalar.properties.isWhitespace || Self.hardURLDelimiters.contains(scalar) {
                    break
                }
                if urlEnd > scheme.upperBound,
                    !inQueryOrFragment,
                    seenPathSlash || (!inUserinfoPassword && (prevScalar == "," || prevScalar == ";")),
                    scalar.value == 0x68 || scalar.value == 0x48,
                    matchesHTTPOrHTTPSScheme(in: scalars, at: urlEnd) != nil
                {
                    break
                }
                if scalar == "?" || scalar == "#" {
                    inQueryOrFragment = true
                } else if !inQueryOrFragment {
                    if scalar == "/" {
                        seenPathSlash = true
                        inUserinfoPassword = false
                        seenAuthorityColon = false
                    } else if !seenPathSlash {
                        if scalar == "@" {
                            inUserinfoPassword = false
                            seenAuthorityColon = false
                        } else if scalar == ":", openBrackets == closeBrackets {
                            seenAuthorityColon = true
                        } else if seenAuthorityColon,
                            !(scalar.value >= 0x30 && scalar.value <= 0x39)
                        {
                            inUserinfoPassword = true
                        }
                    }
                }
                if scalar == "[" {
                    openBrackets += 1
                } else if scalar == "]" {
                    closeBrackets += 1
                }
                prevScalar = scalar
                urlEnd = scalars.index(after: urlEnd)
            }
            var candidateEnd = urlEnd
            var candidateOpenBrackets = openBrackets
            var candidateCloseBrackets = closeBrackets
            while candidateEnd > scheme.upperBound {
                let prev = scalars.index(before: candidateEnd)
                let prevScalar = scalars[prev]
                guard Self.trailingURLPunctuation.contains(prevScalar) else { break }
                if prevScalar == "]" {
                    guard candidateCloseBrackets > candidateOpenBrackets else { break }
                    candidateCloseBrackets -= 1
                } else if prevScalar == "[" {
                    candidateOpenBrackets -= 1
                }
                candidateEnd = prev
            }
            let rawCandidate = String(scalars[scheme.lowerBound..<candidateEnd])
            if let parsed = URL(string: rawCandidate, encodingInvalidCharacters: false) {
                result.append(contentsOf: loggable(parsed).unicodeScalars)
            } else {
                result.append(contentsOf: "(redacted URL)".unicodeScalars)
            }
            result.append(contentsOf: scalars[candidateEnd..<urlEnd])
            cursor = urlEnd
        }
        return String(result)
    }

    private static func nextHTTPOrHTTPSScheme(
        in scalars: String.UnicodeScalarView,
        from start: String.Index,
        maxPrefixScalars: Int
    ) -> Range<String.Index>? {
        var index = start
        var scanned = 0
        while index < scalars.endIndex, scanned <= maxPrefixScalars {
            let code = scalars[index].value
            if code == 0x68 || code == 0x48,
                let schemeEnd = matchesHTTPOrHTTPSScheme(in: scalars, at: index)
            {
                return index..<schemeEnd
            }
            index = scalars.index(after: index)
            scanned += 1
        }
        return nil
    }

    private static func matchesHTTPOrHTTPSScheme(
        in scalars: String.UnicodeScalarView,
        at start: String.Index
    ) -> String.Index? {
        var idx = start
        @inline(__always)
        func consume(_ lower: UInt32, _ upper: UInt32) -> Bool {
            guard idx < scalars.endIndex else { return false }
            let code = scalars[idx].value
            guard code == lower || code == upper else { return false }
            idx = scalars.index(after: idx)
            return true
        }
        guard consume(0x68, 0x48),  // h / H
            consume(0x74, 0x54),  // t / T
            consume(0x74, 0x54),  // t / T
            consume(0x70, 0x50)  // p / P
        else { return nil }
        if idx < scalars.endIndex {
            let code = scalars[idx].value
            if code == 0x73 || code == 0x53 {  // optional s / S
                idx = scalars.index(after: idx)
            }
        }
        guard consume(0x3A, 0x3A),  // :
            consume(0x2F, 0x2F),  // /
            consume(0x2F, 0x2F)  // /
        else { return nil }
        return idx
    }

    private static let trailingURLPunctuation: Set<UnicodeScalar> = [".", ",", ";", ")", "]", "'", "\""]
    private static let hardURLDelimiters: Set<UnicodeScalar> = ["\"", "'", "<", ">", "{", "}", "|", "\\", "`"]
    private static let forbiddenLogScalars = CharacterSet.controlCharacters.union(.newlines)
    private static let maxSanitizedScalars = 512

    private static func isForbiddenLogScalar(_ scalar: UnicodeScalar) -> Bool {
        if forbiddenLogScalars.contains(scalar) { return true }
        switch scalar.value {
        case 0x061C, 0x200E, 0x200F, 0x2028, 0x2029, 0x202A...0x202E, 0x2066...0x2069:
            return true
        default:
            return false
        }
    }

    /// Replaces newlines, control characters, and bidi overrides with spaces, and
    /// caps length so error summaries cannot inject forged log lines or flood logs.
    package static func sanitize(_ string: String, maxLength: Int = maxSanitizedScalars) -> String {
        let cap = max(0, maxLength)
        var result = String.UnicodeScalarView()
        result.reserveCapacity(min(string.unicodeScalars.count, cap))
        var count = 0
        for scalar in string.unicodeScalars {
            guard count < cap else {
                result.append("\u{2026}")
                break
            }
            if isForbiddenLogScalar(scalar) {
                result.append(" ")
            } else {
                result.append(scalar)
            }
            count += 1
        }
        return String(result)
    }
}
