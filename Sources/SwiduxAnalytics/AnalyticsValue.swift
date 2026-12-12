//
//  AnalyticsValue.swift
//  SwiduxAnalytics
//

public import Foundation

/// Provider-agnostic property value for analytics events and user identity.
///
/// Closed enum so service adapters (Mixpanel, Amplitude, etc.) can map
/// deterministically to native types without runtime `Any` surprises.
///
/// Construction is kept ergonomic via `ExpressibleBy*Literal` conformances:
///
/// ```swift
/// let props: [String: AnalyticsValue] = [
///     "amount": 5,          // .int(5)
///     "tier": "pro",        // .string("pro")
///     "active": true,       // .bool(true)
///     "tags": ["a", "b"],   // .array([.string("a"), .string("b")])
/// ]
/// ```
public enum AnalyticsValue: Sendable, Hashable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case date(Date)
    case array([AnalyticsValue])
    case dict([String: AnalyticsValue])
    case null

    /// Treats two `.double(NaN)` values as equal so non-finite floats never
    /// churn diffing (such as auto-identify user properties), while comparing
    /// all other cases structurally.
    public static func == (lhs: AnalyticsValue, rhs: AnalyticsValue) -> Bool {
        switch (lhs, rhs) {
        case (.string(let a), .string(let b)):
            a == b
        case (.int(let a), .int(let b)):
            a == b
        case (.double(let a), .double(let b)):
            (a.isNaN && b.isNaN) || a == b
        case (.bool(let a), .bool(let b)):
            a == b
        case (.date(let a), .date(let b)):
            a == b
        case (.array(let a), .array(let b)):
            a == b
        case (.dict(let a), .dict(let b)):
            a == b
        case (.null, .null):
            true
        default:
            false
        }
    }

    /// Hashes values consistently with ``==(_:_:)``, canonicalizing `NaN` and `-0.0`.
    public func hash(into hasher: inout Hasher) {
        switch self {
        case .string(let value):
            hasher.combine(0)
            hasher.combine(value)
        case .int(let value):
            hasher.combine(1)
            hasher.combine(value)
        case .double(let value):
            hasher.combine(2)
            if value.isNaN {
                hasher.combine(UInt8(1))
                hasher.combine(Double.nan.bitPattern)
            } else {
                let normalized = value == 0 ? 0.0 : value
                hasher.combine(UInt8(0))
                hasher.combine(normalized.bitPattern)
            }
        case .bool(let value):
            hasher.combine(3)
            hasher.combine(value)
        case .date(let value):
            hasher.combine(4)
            hasher.combine(value)
        case .array(let value):
            hasher.combine(5)
            hasher.combine(value)
        case .dict(let value):
            hasher.combine(6)
            hasher.combine(value)
        case .null:
            hasher.combine(7)
        }
    }

    /// Underlying `String` if this value is `.string`, otherwise `nil`.
    public var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    /// Underlying `Int` if this value is `.int`, otherwise `nil`.
    public var intValue: Int? {
        if case .int(let value) = self { value } else { nil }
    }

    /// Underlying `Double` if this value is `.double`, otherwise `nil`.
    public var doubleValue: Double? {
        if case .double(let value) = self { value } else { nil }
    }

    /// Underlying `Bool` if this value is `.bool`, otherwise `nil`.
    public var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    /// Underlying `Date` if this value is `.date`, otherwise `nil`.
    public var dateValue: Date? {
        if case .date(let value) = self { value } else { nil }
    }

    /// Underlying `[AnalyticsValue]` if this value is `.array`, otherwise `nil`.
    public var arrayValue: [AnalyticsValue]? {
        if case .array(let value) = self { value } else { nil }
    }

    /// Underlying `[String: AnalyticsValue]` if this value is `.dict`, otherwise `nil`.
    public var dictValue: [String: AnalyticsValue]? {
        if case .dict(let value) = self { value } else { nil }
    }

    /// `true` when this value is `.null`.
    public var isNull: Bool {
        if case .null = self { true } else { false }
    }
}

extension AnalyticsValue: ExpressibleByStringLiteral {
    /// Wraps a string literal as `.string`.
    public init(stringLiteral value: String) {
        self = .string(value)
    }
}

extension AnalyticsValue: ExpressibleByIntegerLiteral {
    /// Wraps an integer literal as `.int`.
    public init(integerLiteral value: Int) {
        self = .int(value)
    }
}

extension AnalyticsValue: ExpressibleByFloatLiteral {
    /// Wraps a float literal as `.double`.
    public init(floatLiteral value: Double) {
        self = .double(value)
    }
}

extension AnalyticsValue: ExpressibleByBooleanLiteral {
    /// Wraps a boolean literal as `.bool`.
    public init(booleanLiteral value: Bool) {
        self = .bool(value)
    }
}

extension AnalyticsValue: ExpressibleByArrayLiteral {
    /// Wraps an array literal as `.array`.
    public init(arrayLiteral elements: AnalyticsValue...) {
        self = .array(elements)
    }
}

extension AnalyticsValue: ExpressibleByDictionaryLiteral {
    /// Wraps a dictionary literal as `.dict`.
    public init(dictionaryLiteral elements: (String, AnalyticsValue)...) {
        self = .dict(Dictionary(uniqueKeysWithValues: elements))
    }
}

extension AnalyticsValue: ExpressibleByNilLiteral {
    /// Wraps a `nil` literal as `.null`.
    public init(nilLiteral: ()) {
        self = .null
    }
}
