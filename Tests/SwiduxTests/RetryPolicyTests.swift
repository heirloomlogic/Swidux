//
//  RetryPolicyTests.swift
//  SwiduxTests
//
//  Tests for `RetryPolicy` clamping, backoff progression, and overflow safety.
//

import Testing

@testable import Swidux

@Suite("RetryPolicy")
struct RetryPolicyTests {
    @Test("negative delays and attempts below 1 clamp at init and after mutation")
    func clampsNegativeValues() {
        var policy = RetryPolicy(maxAttempts: 0, baseDelay: .seconds(-2), maxDelay: .seconds(-1))
        #expect(policy.maxAttempts == 1)
        #expect(policy.baseDelay == .zero)
        #expect(policy.maxDelay == .zero)
        #expect(policy.delay(afterFailures: 1) == .zero)

        policy.baseDelay = .seconds(-5)
        policy.maxDelay = .seconds(-3)
        #expect(policy.delay(afterFailures: 2) == .zero)

        policy.baseDelay = .seconds(2)
        policy.maxDelay = .seconds(-3)
        #expect(policy.delay(afterFailures: 1) == .zero)
    }

    @Test("first failure clamps baseDelay to maxDelay")
    func firstFailureClampsToMaxDelay() {
        let policy = RetryPolicy(maxAttempts: 3, baseDelay: .seconds(10), maxDelay: .seconds(4))
        #expect(policy.delay(afterFailures: 0) == .seconds(4))
        #expect(policy.delay(afterFailures: 1) == .seconds(4))
        #expect(policy.delay(afterFailures: 2) == .seconds(4))
    }

    @Test("delay doubles iteratively and caps at maxDelay")
    func doublesUntilMaxDelay() {
        let policy = RetryPolicy(maxAttempts: 6, baseDelay: .milliseconds(500), maxDelay: .seconds(3))
        #expect(policy.delay(afterFailures: 1) == .milliseconds(500))
        #expect(policy.delay(afterFailures: 2) == .seconds(1))
        #expect(policy.delay(afterFailures: 3) == .seconds(2))
        #expect(policy.delay(afterFailures: 4) == .seconds(3))
        #expect(policy.delay(afterFailures: 5) == .seconds(3))
    }

    @Test("large durations and large failure counts do not overflow Duration")
    func overflowSafeDoubling() {
        let hugeMax = Duration(secondsComponent: .max, attosecondsComponent: 0)
        let nearHalf = Duration(secondsComponent: .max / 2 + 100, attosecondsComponent: 0)
        let saturating = RetryPolicy(maxAttempts: .max, baseDelay: nearHalf, maxDelay: hugeMax)
        #expect(saturating.delay(afterFailures: 1) == nearHalf)
        #expect(saturating.delay(afterFailures: 2) == hugeMax)
        #expect(saturating.delay(afterFailures: 100) == hugeMax)

        let tinyBase = RetryPolicy(maxAttempts: .max, baseDelay: .nanoseconds(1), maxDelay: .seconds(30))
        #expect(tinyBase.delay(afterFailures: .max) == .seconds(30))
    }
}
