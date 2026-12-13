//
//  ConsoleAnalyticsService.swift
//  SwiduxAnalytics
//

import Foundation
import os

/// Analytics service that logs every call to the unified logging system
/// (`os.Logger`) instead of sending to a provider.
///
/// Use this as the default `service:` while the analytics vendor decision is
/// still open. Unlike the silent ``NoOpAnalyticsService`` (for previews;
/// tests use ``RecordingAnalyticsService``), `ConsoleAnalyticsService` behaves
/// like a micro version of the real thing: every `track`, `identify`, `alias`,
/// `reset`, and `flush` is printed to the Xcode console and Console.app, so
/// analytics wiring can be developed and QA-tested end to end with no SDK and
/// no vendor commitment.
///
/// Swapping in a real provider later is the usual two-line change in
/// `Store.configured()` — nothing else in the app changes.
///
/// > Warning: This service logs the analytics user ID and full property bags
/// > at `privacy: .public` to the unified log, so it emits a fault at init in
/// > Release as a submission tripwire: replace it with a real
/// > `AnalyticsService` before shipping to the App Store.
public struct ConsoleAnalyticsService: AnalyticsService {
    private let logger: Logger

    /// Creates a console-logging analytics service.
    ///
    /// - Parameters:
    ///   - subsystem: OSLog subsystem. Defaults to `"swidux"`.
    ///   - category: OSLog category. Defaults to `"analytics"`.
    public init(subsystem: String = "swidux", category: String = "analytics") {
        self.logger = Logger(subsystem: subsystem, category: category)
        #if !DEBUG
        // Deliberate for TestFlight/QA, fatal for the App Store. Loud and
        // greppable in Console/sysdiagnose during submission prep.
        logger.fault(
            """
            ConsoleAnalyticsService active in a Release build — analytics identity \
            and properties are logged PUBLICLY to the unified log. Replace with a \
            real AnalyticsService before App Store submission.
            """
        )
        #endif
    }

    /// Logs the event name and its properties.
    public func track(_ event: AnalyticsEvent) async {
        let safeName = sanitizeConsoleText(event.name)
        warnIfNonFiniteDoubles(in: event.properties, context: "event '\(safeName)'")
        let safeProps = consoleAnalyticsPropertiesDescription(event.properties)
        logger.info("track \(safeName, privacy: .public) \(safeProps, privacy: .public)")
    }

    /// Logs the identified user ID and people properties.
    public func identify(userID: String, properties: [String: AnalyticsValue]) async {
        let safeUser = sanitizeConsoleText(userID)
        warnIfNonFiniteDoubles(in: properties, context: "identify '\(safeUser)'")
        let safeProps = consoleAnalyticsPropertiesDescription(properties)
        logger.info("identify \(safeUser, privacy: .public) \(safeProps, privacy: .public)")
    }

    /// Logs the alias link.
    public func alias(newID: String, previousID: String?) async {
        let safeNew = sanitizeConsoleText(newID)
        let safePrev = previousID.map(sanitizeConsoleText) ?? "nil"
        logger.info("alias \(safeNew, privacy: .public) <- \(safePrev, privacy: .public)")
    }

    /// Logs the identity reset.
    public func reset() async {
        logger.info("reset")
    }

    /// Logs the flush marker.
    public func flush() async {
        logger.info("flush")
    }

    private func warnIfNonFiniteDoubles(in properties: [String: AnalyticsValue], context: String) {
        for (key, value) in properties where value.containsNonFiniteDouble {
            let safeKey = sanitizeConsoleText(key)
            logger.warning(
                "Analytics \(context, privacy: .public) contains non-finite Double for key '\(safeKey, privacy: .public)'."
            )
        }
    }
}

private let maxConsoleStringLength = 512

/// Escapes newlines/control characters and caps rendered length so console log
/// lines cannot be forged or flooded by arbitrary event values, without splitting
/// multi-scalar grapheme clusters or multi-character escape sequences.
func sanitizeConsoleText(_ text: String) -> String {
    if text.utf8.count <= maxConsoleStringLength,
        text.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F })
    {
        return text
    }
    var kept: [(text: String, width: Int)] = []
    kept.reserveCapacity(min(text.utf8.count, maxConsoleStringLength))
    var totalWidth = 0

    func push(_ tokenText: String, width: Int) -> String? {
        if totalWidth + width > maxConsoleStringLength {
            while totalWidth + 1 > maxConsoleStringLength, let popped = kept.popLast() {
                totalWidth -= popped.width
            }
            return kept.map(\.text).joined() + "\u{2026}"
        }
        kept.append((tokenText, width))
        totalWidth += width
        return nil
    }

    for character in text {
        let boundedScalars = character.unicodeScalars.prefix(32)
        if boundedScalars.allSatisfy({ controlScalarReplacement($0) == nil }) {
            let token =
                boundedScalars.endIndex != character.unicodeScalars.endIndex
                ? String(boundedScalars) : String(character)
            if let truncated = push(token, width: 1) { return truncated }
            continue
        }
        var nonControlScalars = String.UnicodeScalarView()
        for scalar in boundedScalars {
            if let replacement = controlScalarReplacement(scalar) {
                if !nonControlScalars.isEmpty {
                    for ch in String(nonControlScalars) {
                        if let truncated = push(String(ch), width: 1) { return truncated }
                    }
                    nonControlScalars.removeAll()
                }
                if let truncated = push(replacement, width: replacement.count) { return truncated }
            } else {
                nonControlScalars.append(scalar)
            }
        }
        if !nonControlScalars.isEmpty {
            for ch in String(nonControlScalars) {
                if let truncated = push(String(ch), width: 1) { return truncated }
            }
        }
    }

    return kept.map(\.text).joined()
}

private func controlScalarReplacement(_ scalar: UnicodeScalar) -> String? {
    switch scalar.value {
    case 0x0A:
        "\\n"
    case 0x0D:
        "\\r"
    case 0x09:
        "\\t"
    case 0x00..<0x20, 0x7F, 0x80...0x9F, 0x061C, 0x200E, 0x200F, 0x2028, 0x2029,
        0x202A...0x202E, 0x2066...0x2069:
        " "
    default:
        nil
    }
}

private let maxConsoleNestingDepth = 8
private let maxConsoleCollectionItems = 32

extension AnalyticsValue {
    fileprivate var containsNonFiniteDouble: Bool {
        var stack = [self]
        while let current = stack.popLast() {
            switch current {
            case .double(let value):
                if !value.isFinite { return true }
            case .array(let elements):
                stack.append(contentsOf: elements)
            case .dict(let dict):
                stack.append(contentsOf: dict.values)
            case .string, .int, .bool, .date, .null:
                break
            }
        }
        return false
    }
}

/// Renders a single ``AnalyticsValue`` as a human-readable string for console
/// output. Dictionary keys are sorted so output is deterministic; nesting and
/// collection length are bounded to avoid log flooding.
func consoleAnalyticsDescription(_ value: AnalyticsValue, depth: Int = 0) -> String {
    guard depth < maxConsoleNestingDepth else { return "<max-depth>" }
    switch value {
    case .string(let string):
        return sanitizeConsoleText(string)
    case .int(let int):
        return String(int)
    case .double(let double):
        return String(double)
    case .bool(let bool):
        return bool ? "true" : "false"
    case .date(let date):
        return date.ISO8601Format()
    case .null:
        return "null"
    case .array(let elements):
        let shown = elements.prefix(maxConsoleCollectionItems).map {
            consoleAnalyticsDescription($0, depth: depth + 1)
        }
        let remaining = elements.count - shown.count
        let body =
            shown.joined(separator: ", ")
            + (remaining > 0 ? ", \u{2026}(+\(remaining) more)" : "")
        return "[" + body + "]"
    case .dict(let dict):
        let sorted = dict.sorted { $0.key < $1.key }
        let shown = sorted.prefix(maxConsoleCollectionItems).map {
            "\(sanitizeConsoleText($0.key)): \(consoleAnalyticsDescription($0.value, depth: depth + 1))"
        }
        let remaining = sorted.count - shown.count
        let body =
            shown.joined(separator: ", ")
            + (remaining > 0 ? ", \u{2026}(+\(remaining) more)" : "")
        return "{" + body + "}"
    }
}

/// Renders an analytics property bag as a sorted, comma-separated string.
/// Returns `"{}"` for an empty bag.
func consoleAnalyticsPropertiesDescription(_ properties: [String: AnalyticsValue]) -> String {
    guard !properties.isEmpty else { return "{}" }
    let sorted = properties.sorted { $0.key < $1.key }
    let shown = sorted.prefix(maxConsoleCollectionItems).map {
        "\(sanitizeConsoleText($0.key))=\(consoleAnalyticsDescription($0.value, depth: 0))"
    }
    let remaining = sorted.count - shown.count
    return shown.joined(separator: ", ")
        + (remaining > 0 ? ", \u{2026}(+\(remaining) more)" : "")
}
