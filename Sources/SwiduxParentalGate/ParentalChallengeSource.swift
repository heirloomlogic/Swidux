//
//  ParentalChallengeSource.swift
//  SwiduxParentalGate
//

/// A source of math challenges for the parental gate.
public struct ParentalChallengeSource: Sendable {
    /// Produces a fresh challenge each time it is called.
    public let generate: @MainActor () -> MathChallenge

    /// Creates a source from a closure that generates a challenge on demand.
    public init(generate: @escaping @MainActor () -> MathChallenge) {
        self.generate = generate
    }

    /// A standard source producing non-trivial arithmetic challenges suitable
    /// for parental gates (two-digit addition with carry, two-digit subtraction
    /// with borrow, and upper single/double-digit multiplication).
    public static let standard = ParentalChallengeSource {
        let op = MathChallenge.Op.allCases.randomElement() ?? .plus
        switch op {
        case .plus:
            let onesA = Int.random(in: 5...9)
            let onesB = Int.random(in: (10 - onesA)...9)
            let left = Int.random(in: 1...4) * 10 + onesA
            let right = Int.random(in: 1...4) * 10 + onesB
            return MathChallenge(left: left, right: right, op: .plus)
        case .minus:
            let tensA = Int.random(in: 3...8)
            let onesA = Int.random(in: 0...7)
            let tensB = Int.random(in: 1...(tensA - 1))
            let onesB = Int.random(in: (onesA + 1)...9)
            let left = tensA * 10 + onesA
            let right = tensB * 10 + onesB
            return MathChallenge(left: left, right: right, op: .minus)
        case .times:
            let left = Int.random(in: 6...12)
            let right = Int.random(in: 7...12)
            return MathChallenge(left: left, right: right, op: .times)
        }
    }

    /// A source that always returns the given challenge.
    public static func fixed(_ challenge: MathChallenge) -> ParentalChallengeSource {
        ParentalChallengeSource { challenge }
    }
}
