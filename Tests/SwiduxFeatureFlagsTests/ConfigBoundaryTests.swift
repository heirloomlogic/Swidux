import Foundation
import Testing

@testable import SwiduxFeatureFlags

@Suite("Remote config numeric boundaries")
struct ConfigBoundaryTests {
    @Test("Out-of-range rollout is rejected", arguments: [-1, 101, Int.max, Int.min])
    func invalidRollout(_ rollout: Int) {
        let json = """
            {"version":1,"flags":{"x":{"type":"boolean","rollout":\(rollout)}}}
            """
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FeatureFlagsConfig.self, from: Data(json.utf8))
        }
    }

    @Test("Oversized weights throw instead of overflowing")
    func overflowingWeights() {
        let json = """
            {"version":1,"flags":{"x":{"type":"variant","variants":[
            {"value":"a","weight":\(Int.max)},{"value":"b","weight":1}]}}}
            """
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FeatureFlagsConfig.self, from: Data(json.utf8))
        }
    }

    @Test("Variant flag with more than 256 variants is rejected")
    func rejectsExcessiveVariantCount() {
        let entries = (0..<257).map { index -> String in
            let weight = index == 0 ? 100 : 0
            return #"{"value":"v\#(index)","weight":\#(weight)}"#
        }.joined(separator: ",")
        let json = #"{"version":1,"flags":{"x":{"type":"variant","variants":[\#(entries)]}}}"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FeatureFlagsConfig.self, from: Data(json.utf8))
        }
    }

    @Test("FeatureFlagsConfig rejects configs exceeding maxFlagCount on decode and validation")
    func rejectsExcessiveFlagCount() throws {
        let count = FeatureFlagsConfig.maxFlagCount + 1
        let entries = (0..<count)
            .map { #""f\#($0)":{"type":"boolean","rollout":50}"# }
            .joined(separator: ",")
        let json = #"{"version":1,"flags":{\#(entries)}}"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FeatureFlagsConfig.self, from: Data(json.utf8))
        }

        let built = FeatureFlagsConfig(
            version: 1,
            flags: Dictionary(
                uniqueKeysWithValues: (0..<count).map { ("f\($0)", .boolean(rollout: 50)) }
            )
        )
        #expect(!built.isValid)
        #expect(built.validationErrors().contains { $0.contains("exceeds \(FeatureFlagsConfig.maxFlagCount)") })

        // Many unknown-type flags are capped in diagnostics without breaking valid flags.
        let unknownEntries = (0..<12)
            .map { #""unk\n\#($0)":{"type":"future\n\#($0)"}"# }
            .joined(separator: ",")
        let mixedJSON = #"{"version":1,"flags":{"ok":{"type":"boolean","rollout":100},\#(unknownEntries)}}"#
        let decoded = try JSONDecoder().decode(FeatureFlagsConfig.self, from: Data(mixedJSON.utf8))
        #expect(decoded.flags == ["ok": .boolean(rollout: 100)])
    }
}
