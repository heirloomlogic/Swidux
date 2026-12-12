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
        warnIfNonFiniteDoubles(in: event.properties, context: "event '\(sanitizeConsoleText(event.name))'")
        let safeName = sanitizeConsoleText(event.name)
        let safeProps = consoleAnalyticsPropertiesDescription(event.properties)
        logger.info("track \(safeName, privacy: .public) \(safeProps, privacy: .public)")
    }

    /// Logs the identified user ID and people properties.
    public func identify(userID: String, properties: [String: AnalyticsValue]) async {
        warnIfNonFiniteDoubles(in: properties, context: "identify '\(sanitizeConsoleText(userID))'")
        let safeUser = sanitizeConsoleText(userID)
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
/// lines cannot be forged or flooded by arbitrary event values.
func sanitizeConsoleText(_ text: String) -> String {
    var result = ""
    result.reserveCapacity(min(text.utf8.count, maxConsoleStringLength))
    var length = 0
    for scalar in text.unicodeScalars {
        let replacement: String?
        switch scalar.value {
        case 0x0A:
            replacement = "\\n"
        case 0x0D:
            replacement = "\\r"
        case 0x09:
            replacement = "\\t"
        case 0x00..<0x20, 0x7F, 0x80...0x9F, 0x2028, 0x2029:
            replacement = " "
        default:
            replacement = nil
        }
        let scalarLength = replacement?.count ?? 1
        if length + scalarLength > maxConsoleStringLength {
            if result.count >= maxConsoleStringLength {
                return String(result.prefix(maxConsoleStringLength - 1)) + "\u{2026}"
            }
            return result + "\u{2026}"
        }
        if let replacement {
            result.append(replacement)
        } else {
            result.unicodeScalars.append(scalar)
        }
        length += scalarLength
    }
    return result
}

extension AnalyticsValue {
    fileprivate var containsNonFiniteDouble: Bool {
        switch self {
        case .double(let value):
            !value.isFinite
        case .array(let elements):
            elements.contains(where: \.containsNonFiniteDouble)
        case .dict(let dict):
            dict.values.contains(where: \.containsNonFiniteDouble)
        case .string, .int, .bool, .date, .null:
            false
        }
    }
}

/// Renders a single ``AnalyticsValue`` as a human-readable string for console
/// output. Dictionary keys are sorted so output is deterministic.
func consoleAnalyticsDescription(_ value: AnalyticsValue) -> String {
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
        return "[" + elements.map(consoleAnalyticsDescription).joined(separator: ", ") + "]"
    case .dict(let dict):
        let body = dict.sorted { $0.key < $1.key }
            .map { "\(sanitizeConsoleText($0.key)): \(consoleAnalyticsDescription($0.value))" }
            .joined(separator: ", ")
        return "{" + body + "}"
    }
}

/// Renders an analytics property bag as a sorted, comma-separated string.
/// Returns `"{}"` for an empty bag.
func consoleAnalyticsPropertiesDescription(_ properties: [String: AnalyticsValue]) -> String {
    guard !properties.isEmpty else { return "{}" }
    return properties.sorted { $0.key < $1.key }
        .map { "\(sanitizeConsoleText($0.key))=\(consoleAnalyticsDescription($0.value))" }
        .joined(separator: ", ")
}
