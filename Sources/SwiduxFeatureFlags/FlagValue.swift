//
//  FlagValue.swift
//  SwiduxFeatureFlags
//

import Foundation

/// A scalar Swift type supported by ``ValueFlag`` and ``FlagValue``.
///
/// Conforming types shipped by `SwiduxFeatureFlags` are `Bool`, `Int`,
/// `Double`, and `String`.
public protocol FlagScalar: Sendable, Hashable {}

extension Bool: FlagScalar {}
extension Int: FlagScalar {}
extension Double: FlagScalar {}
extension String: FlagScalar {}

/// A typed value for a feature flag — boolean, integer, double, or string.
///
/// Closed enum so the wire format and evaluation paths can never produce a
/// runtime `Any`. Constructed by decoding the JSON wire format or supplied
/// programmatically as a local override.
public enum FlagValue: Sendable, Hashable, Codable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    /// Decodes a single JSON scalar — `Bool`, `Int`, `Double`, or `String`.
    /// Order matters: `Bool` is checked before `Int` so `true` doesn't decode as `1`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let v = try? container.decode(Bool.self) {
            self = .bool(v)
            return
        }
        if let v = try? container.decode(Int.self) {
            self = .int(v)
            return
        }
        if let v = try? container.decode(Double.self) {
            guard v.isFinite else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "FlagValue double must be finite"
                )
            }
            self = .double(v)
            return
        }
        if let v = try? container.decode(String.self) {
            self = .string(v)
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "FlagValue must be Bool, Int, Double, or String"
        )
    }

    /// Encodes the underlying scalar as a single JSON value.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v):
            guard v.isFinite else {
                throw EncodingError.invalidValue(
                    v,
                    EncodingError.Context(
                        codingPath: encoder.codingPath,
                        debugDescription: "FlagValue double must be finite"
                    )
                )
            }
            try container.encode(v)
        case .string(let v): try container.encode(v)
        }
    }

    /// `false` when this value is a non-finite `Double` (`NaN` or `±infinity`).
    var isFinite: Bool {
        if case .double(let value) = self { return value.isFinite }
        return true
    }

    /// Wraps a supported scalar flag value into its wire enum representation.
    package init?<Value: FlagScalar>(scalar value: Value) {
        switch value {
        case let v as Bool: self = .bool(v)
        case let v as Int: self = .int(v)
        case let v as Double: self = .double(v)
        case let v as String: self = .string(v)
        default: return nil
        }
    }

    /// Extracts a supported scalar flag value, coercing whole-number `.int`
    /// values to `Double` when reading as `Double`.
    package func scalar<Value: FlagScalar>(as type: Value.Type = Value.self) -> Value? {
        switch (type, self) {
        case (is Bool.Type, .bool(let v)): return v as? Value
        case (is Int.Type, .int(let v)): return v as? Value
        case (is Double.Type, .double(let v)): return v as? Value
        case (is Double.Type, .int(let v)): return Double(v) as? Value
        case (is String.Type, .string(let v)): return v as? Value
        default: return nil
        }
    }
}
