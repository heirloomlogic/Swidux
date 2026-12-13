//
//  FeatureFlagsActionTests.swift
//  SwiduxFeatureFlagsTests
//

import Foundation
import Testing

@testable import SwiduxFeatureFlags

@Suite("FeatureFlagsAction")
struct FeatureFlagsActionTests {
    enum Layout: String { case control, treatment }
    enum OtherLayout: String { case control, treatment }

    @Test("action is Sendable and Equatable across all cases")
    func allCases() {
        let cases: [FeatureFlagsAction] = [
            .refresh,
            .forceRefresh,
            .refreshSucceeded(.empty, fetchedAt: Date(timeIntervalSince1970: 0)),
            .refreshFailed("oops"),
            .setLocalOverride(key: "k", value: .bool(true)),
            .clearLocalOverride(key: "k"),
            .clearAllLocalOverrides,
            .recordExposure(of: BoolFlag("k")),
            .resetExposures,
        ]
        #expect(FeatureFlagsAction.refresh == FeatureFlagsAction.refresh)
        #expect(FeatureFlagsAction.refresh != .forceRefresh)
        #expect(cases.count == 9)
    }

    @Test("exposures are equal exactly when they name the same key, flag type, and bucketing ID")
    func exposureEquality() {
        let layout = VariantFlag<Layout>("layout", default: .control)
        #expect(FeatureFlagsAction.recordExposure(of: layout) == .recordExposure(of: layout))
        #expect(
            FeatureFlagsAction.recordExposure(of: layout)
                != .recordExposure(of: VariantFlag<OtherLayout>("layout", default: .control))
        )
        #expect(
            FeatureFlagsAction.recordExposure(of: layout)
                != .recordExposure(of: layout, bucketingID: "team-1")
        )
        #expect(
            FeatureFlagsAction.recordExposure(of: BoolFlag("layout"))
                != .recordExposure(of: VariantFlag<Layout>("other", default: .control))
        )
    }

    @Test("typed setLocalOverride and clearLocalOverride convenience factories match wire keys")
    func typedOverrideFactories() {
        let boolFlag = BoolFlag("b")
        let variantFlag = VariantFlag<Layout>("v", default: .control)
        let intFlag = ValueFlag<Int>("i", default: 1)
        let doubleFlag = ValueFlag<Double>("d", default: 1.5)
        let stringFlag = ValueFlag<String>("s", default: "a")
        let valueBoolFlag = ValueFlag<Bool>("vb", default: false)

        #expect(
            FeatureFlagsAction.setLocalOverride(boolFlag, to: true)
                == .setLocalOverride(key: "b", value: .bool(true))
        )
        #expect(
            FeatureFlagsAction.setLocalOverride(variantFlag, to: .treatment)
                == .setLocalOverride(key: "v", value: .string("treatment"))
        )
        #expect(FeatureFlagsAction.setLocalOverride(intFlag, to: 42) == .setLocalOverride(key: "i", value: .int(42)))
        #expect(
            FeatureFlagsAction.setLocalOverride(doubleFlag, to: 2.5)
                == .setLocalOverride(key: "d", value: .double(2.5))
        )
        #expect(
            FeatureFlagsAction.setLocalOverride(stringFlag, to: "z")
                == .setLocalOverride(key: "s", value: .string("z"))
        )
        #expect(
            FeatureFlagsAction.setLocalOverride(valueBoolFlag, to: true)
                == .setLocalOverride(key: "vb", value: .bool(true))
        )

        #expect(FeatureFlagsAction.clearLocalOverride(boolFlag) == .clearLocalOverride(key: "b"))
        #expect(FeatureFlagsAction.clearLocalOverride(variantFlag) == .clearLocalOverride(key: "v"))
        #expect(FeatureFlagsAction.clearLocalOverride(intFlag) == .clearLocalOverride(key: "i"))
    }

    @Test("FlagExposure description redacts explicit bucketingID")
    func exposureDescriptionRedactsBucketingID() {
        let action = FeatureFlagsAction.recordExposure(of: BoolFlag("k"), bucketingID: "user-secret-123")
        guard case .recordFlagExposure(let exposure) = action else {
            Issue.record("Expected recordFlagExposure")
            return
        }
        let desc = String(describing: exposure)
        #expect(desc.contains("k"))
        #expect(!desc.contains("user-secret-123"))
        #expect(desc.contains("<redacted>"))

        let blankID = FeatureFlagsAction.recordExposure(of: BoolFlag("k"), bucketingID: "  \n ")
        guard case .recordFlagExposure(let blankExposure) = blankID else {
            Issue.record("Expected recordFlagExposure")
            return
        }
        #expect(blankExposure.bucketingID == nil)
        #expect(blankID == .recordExposure(of: BoolFlag("k")))
    }
}
