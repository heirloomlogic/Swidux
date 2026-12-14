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
        var result = ""
        result.reserveCapacity(text.count)
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let remaining = text[cursor...]
            let httpRange = remaining.range(of: "http://", options: .caseInsensitive)
            let httpsRange = remaining.range(of: "https://", options: .caseInsensitive)
            let nextScheme: Range<String.Index>?
            switch (httpRange, httpsRange) {
            case (let a?, let b?):
                nextScheme = a.lowerBound <= b.lowerBound ? a : b
            case (let a?, nil):
                nextScheme = a
            case (nil, let b?):
                nextScheme = b
            case (nil, nil):
                nextScheme = nil
            }
            guard let schemeRange = nextScheme else {
                result.append(contentsOf: remaining)
                break
            }
            result.append(contentsOf: text[cursor..<schemeRange.lowerBound])
            var urlEnd = schemeRange.upperBound
            while urlEnd < text.endIndex, !text[urlEnd].isWhitespace {
                urlEnd = text.index(after: urlEnd)
            }
            var candidateEnd = urlEnd
            while candidateEnd > schemeRange.upperBound {
                let prev = text.index(before: candidateEnd)
                guard Self.trailingURLPunctuation.contains(text[prev]) else { break }
                candidateEnd = prev
            }
            let rawCandidate = String(text[schemeRange.lowerBound..<candidateEnd])
            if let parsed = URL(string: rawCandidate) {
                result.append(loggable(parsed))
            } else {
                result.append("(redacted URL)")
            }
            result.append(contentsOf: text[candidateEnd..<urlEnd])
            cursor = urlEnd
        }
        return result
    }

    private static let trailingURLPunctuation: Set<Character> = [".", ",", ";", ")", "]", "'", "\""]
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
