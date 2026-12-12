//
//  FlagValueTests.swift
//  SwiduxFeatureFlagsTests
//

import Foundation
import Testing

@testable import SwiduxFeatureFlags

@Suite("FlagValue")
struct FlagValueTests {
    @Test("decodes JSON bool")
    func decodesBool() throws {
        let data = "true".data(using: .utf8)!
        let value = try JSONDecoder().decode(FlagValue.self, from: data)
        #expect(value == .bool(true))
    }

    @Test("decodes JSON int")
    func decodesInt() throws {
        let data = "42".data(using: .utf8)!
        let value = try JSONDecoder().decode(FlagValue.self, from: data)
        #expect(value == .int(42))
    }

    @Test("decodes JSON double")
    func decodesDouble() throws {
        let data = "3.14".data(using: .utf8)!
        let value = try JSONDecoder().decode(FlagValue.self, from: data)
        #expect(value == .double(3.14))
    }

    @Test("decodes JSON string")
    func decodesString() throws {
        let data = "\"hello\"".data(using: .utf8)!
        let value = try JSONDecoder().decode(FlagValue.self, from: data)
        #expect(value == .string("hello"))
    }

    @Test("encodes round-trip")
    func encodeRoundTrip() throws {
        let cases: [FlagValue] = [.bool(true), .int(42), .double(3.14), .string("x")]
        for original in cases {
            let data = try JSONEncoder().encode(original)
            let decoded = try JSONDecoder().decode(FlagValue.self, from: data)
            #expect(decoded == original)
        }
    }

    @Test("rejects non-finite doubles when decoding and encoding", arguments: ["NaN", "Infinity", "-Infinity"])
    func rejectsNonFiniteDoubles(_ token: String) {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        let data = Data("\"\(token)\"".utf8)
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(FlagValue.self, from: data)
        }

        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )
        #expect(throws: EncodingError.self) {
            _ = try encoder.encode(FlagValue.double(.nan))
        }
        #expect(throws: EncodingError.self) {
            _ = try encoder.encode(FlagValue.double(.infinity))
        }
    }

    @Test("custom FlagScalar types encode, decode overrides, and evaluate safely")
    func customFlagScalarConformance() {
        struct Percentage: FlagScalar {
            let value: Int
            var flagValue: FlagValue { .int(value) }
            init(_ value: Int) { self.value = value }
            init?(flagValue: FlagValue) {
                guard case .int(let intValue) = flagValue, (0...100).contains(intValue) else {
                    return nil
                }
                self.value = intValue
            }
        }

        let flag = ValueFlag<Percentage>("rollout_cap", default: Percentage(10))
        let action = FeatureFlagsAction.setLocalOverride(flag, to: Percentage(75))
        #expect(action == .setLocalOverride(key: "rollout_cap", value: .int(75)))

        let state = FeatureFlagsState(
            config: FeatureFlagsConfig(version: 1, flags: ["rollout_cap": .value(.int(50))])
        )
        #expect(state.value(of: flag) == Percentage(50))

        let overridden = FeatureFlagsState(localOverrides: ["rollout_cap": .int(80)])
        #expect(overridden.value(of: flag) == Percentage(80))
    }
}
