import Foundation
import SwiduxFeatureFlags
import Testing

@testable import Counter

@MainActor
@Suite("Feature flag governance")
struct FeatureFlagGovernanceTests {
    /// Fails — naming each offending flag and its owner — when any feature flag
    /// is malformed, duplicated, or outlived its expiry. Retire the flag or
    /// bump the expiry in `FlagManifest`.
    @Test("no feature flag fails governance audit")
    func noForeverFlags() async throws {
        let bundled = try await BundledFeatureFlagsService().fetch()
        let issues = FlagGovernance.audit(FlagManifest.all, knownConfig: bundled)
        #expect(issues.isEmpty, "\(issues.joined(separator: "\n"))")
    }
}
