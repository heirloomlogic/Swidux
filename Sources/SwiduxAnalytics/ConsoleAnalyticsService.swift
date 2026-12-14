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
        var scanBudget = maxNonFiniteBagScanNodes
        var emitted = 0
        var extra = 0
        for (key, value) in properties.sorted(by: { $0.key < $1.key }) {
            guard scanBudget > 0 else { break }
            if value.containsNonFiniteDouble(nodeBudget: &scanBudget) {
                if emitted < 5 {
                    let safeKey = sanitizeConsoleText(key)
                    logger.warning(
                        "Analytics \(context, privacy: .public) contains non-finite Double for key '\(safeKey, privacy: .public)'."
                    )
                    emitted += 1
                } else {
                    extra += 1
                }
            }
        }
        if extra > 0 {
            logger.warning(
                "Analytics \(context, privacy: .public) contains \(extra) additional key(s) with non-finite Double values."
            )
        }
    }
}

private let maxConsoleStringLength = 512
private let maxConsoleUTF8Bytes = 16_384
private let maxNonFiniteScanNodes = 1_024
private let maxNonFiniteBagScanNodes = 4_096

/// Escapes newlines/control characters and caps rendered length so console log
/// lines cannot be forged or flooded by arbitrary event values, without splitting
/// multi-scalar grapheme clusters or multi-character escape sequences.
func sanitizeConsoleText(_ text: String) -> String {
    if text.utf8.count <= maxConsoleStringLength,
        text.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F })
    {
        return text
    }
    var output = ""
    output.reserveCapacity(min(text.utf8.count, maxConsoleStringLength))
    var totalWidth = 0
    var totalBytes = 0
    var rollbackEnd = output.startIndex

    func appendToken(_ token: String, width: Int) -> Bool {
        let tokenBytes = token.utf8.count
        if totalWidth + width > maxConsoleStringLength || totalBytes + tokenBytes > maxConsoleUTF8Bytes {
            return false
        }
        output.append(token)
        totalWidth += width
        totalBytes += tokenBytes
        if totalWidth + 1 <= maxConsoleStringLength && totalBytes + 3 <= maxConsoleUTF8Bytes {
            rollbackEnd = output.endIndex
        }
        return true
    }

    func finishTruncated() -> String {
        if rollbackEnd < output.endIndex {
            output.removeSubrange(rollbackEnd..<output.endIndex)
        }
        output.append("\u{2026}")
        return output
    }

    func appendNonControl(_ scalars: inout String.UnicodeScalarView) -> Bool {
        guard !scalars.isEmpty else { return true }
        for ch in String(scalars) where !appendToken(String(ch), width: 1) {
            return false
        }
        scalars.removeAll()
        return true
    }

    for character in text {
        let boundedScalars = character.unicodeScalars.prefix(32)
        if boundedScalars.allSatisfy({ controlScalarReplacement($0) == nil }) {
            let token =
                boundedScalars.endIndex != character.unicodeScalars.endIndex
                ? String(boundedScalars) : String(character)
            if !appendToken(token, width: 1) { return finishTruncated() }
            continue
        }
        var nonControlScalars = String.UnicodeScalarView()
        for scalar in boundedScalars {
            if let replacement = controlScalarReplacement(scalar) {
                if !appendNonControl(&nonControlScalars) { return finishTruncated() }
                if !appendToken(replacement, width: replacement.count) { return finishTruncated() }
            } else {
                nonControlScalars.append(scalar)
            }
        }
        if !appendNonControl(&nonControlScalars) { return finishTruncated() }
    }

    return output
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
private let maxConsoleRenderNodes = 256
private let maxConsoleRenderChars = 4_096

private struct ConsoleRenderBudget {
    var remainingNodes = maxConsoleRenderNodes
    var remainingChars = maxConsoleRenderChars
}

extension AnalyticsValue {
    fileprivate var containsNonFiniteDouble: Bool {
        var budget = maxNonFiniteScanNodes
        return containsNonFiniteDouble(nodeBudget: &budget)
    }

    fileprivate func containsNonFiniteDouble(nodeBudget remainingNodes: inout Int) -> Bool {
        var stack = [self]
        while let current = stack.popLast() {
            guard remainingNodes > 0 else { return false }
            remainingNodes -= 1
            switch current {
            case .double(let value):
                if !value.isFinite { return true }
            case .array(let elements):
                stack.append(contentsOf: elements.prefix(remainingNodes))
            case .dict(let dict):
                stack.append(contentsOf: dict.values.prefix(remainingNodes))
            case .string, .int, .bool, .date, .null:
                break
            }
        }
        return false
    }
}

/// Renders a single ``AnalyticsValue`` as a human-readable string for console
/// output. Dictionary keys are sorted so output is deterministic; nesting,
/// collection length, node count, and total output length are bounded to avoid log flooding.
func consoleAnalyticsDescription(_ value: AnalyticsValue, depth: Int = 0) -> String {
    var budget = ConsoleRenderBudget()
    return renderConsoleValue(value, depth: depth, budget: &budget)
}

private func renderConsoleValue(
    _ value: AnalyticsValue,
    depth: Int,
    budget: inout ConsoleRenderBudget
) -> String {
    guard budget.remainingNodes > 0, budget.remainingChars > 0 else { return "<truncated>" }
    budget.remainingNodes -= 1

    func consume(_ text: String) -> String {
        budget.remainingChars = max(0, budget.remainingChars - text.count)
        return text
    }

    guard depth < maxConsoleNestingDepth else { return consume("<max-depth>") }

    switch value {
    case .string(let string):
        return consume(sanitizeConsoleText(string))
    case .int(let int):
        return consume(String(int))
    case .double(let double):
        return consume(String(double))
    case .bool(let bool):
        return consume(bool ? "true" : "false")
    case .date(let date):
        return consume(date.ISO8601Format())
    case .null:
        return consume("null")
    case .array(let elements):
        var shown: [String] = []
        for element in elements.prefix(maxConsoleCollectionItems) {
            if budget.remainingNodes <= 0 || budget.remainingChars <= 0 { break }
            if !shown.isEmpty {
                budget.remainingChars = max(0, budget.remainingChars - 2)
            }
            shown.append(renderConsoleValue(element, depth: depth + 1, budget: &budget))
        }
        let remaining = elements.count - shown.count
        let suffix = remaining > 0 ? "\(shown.isEmpty ? "" : ", ")\u{2026}(+\(remaining) more)" : ""
        let body = shown.joined(separator: ", ") + suffix
        budget.remainingChars = max(0, budget.remainingChars - 2 - suffix.count)
        return "[" + body + "]"
    case .dict(let dict):
        let sorted = dict.sorted { $0.key < $1.key }
        var shown: [String] = []
        for (key, element) in sorted.prefix(maxConsoleCollectionItems) {
            if budget.remainingNodes <= 0 || budget.remainingChars <= 0 { break }
            if !shown.isEmpty {
                budget.remainingChars = max(0, budget.remainingChars - 2)
            }
            let safeKey = sanitizeConsoleText(key)
            budget.remainingChars = max(0, budget.remainingChars - safeKey.count - 2)
            let renderedValue = renderConsoleValue(element, depth: depth + 1, budget: &budget)
            shown.append("\(safeKey): \(renderedValue)")
        }
        let remaining = sorted.count - shown.count
        let suffix = remaining > 0 ? "\(shown.isEmpty ? "" : ", ")\u{2026}(+\(remaining) more)" : ""
        let body = shown.joined(separator: ", ") + suffix
        budget.remainingChars = max(0, budget.remainingChars - 2 - suffix.count)
        return "{" + body + "}"
    }
}

/// Renders an analytics property bag as a sorted, comma-separated string.
/// Returns `"{}"` for an empty bag.
func consoleAnalyticsPropertiesDescription(_ properties: [String: AnalyticsValue]) -> String {
    guard !properties.isEmpty else { return "{}" }
    let sorted = properties.sorted { $0.key < $1.key }
    var budget = ConsoleRenderBudget()
    var shown: [String] = []
    for (key, element) in sorted.prefix(maxConsoleCollectionItems) {
        if budget.remainingNodes <= 0 || budget.remainingChars <= 0 { break }
        if !shown.isEmpty {
            budget.remainingChars = max(0, budget.remainingChars - 2)
        }
        let safeKey = sanitizeConsoleText(key)
        budget.remainingChars = max(0, budget.remainingChars - safeKey.count - 1)
        let renderedValue = renderConsoleValue(element, depth: 0, budget: &budget)
        shown.append("\(safeKey)=\(renderedValue)")
    }
    let remaining = sorted.count - shown.count
    let suffix = remaining > 0 ? "\(shown.isEmpty ? "" : ", ")\u{2026}(+\(remaining) more)" : ""
    return shown.joined(separator: ", ") + suffix
}
