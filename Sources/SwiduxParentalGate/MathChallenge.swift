//
//  MathChallenge.swift
//  SwiduxParentalGate
//

/// A simple arithmetic problem used as a parental gate challenge.
public struct MathChallenge: Sendable, Equatable, Hashable, Codable {
    /// Left-hand operand.
    public let left: Int
    /// Right-hand operand.
    public let right: Int
    /// Arithmetic operator applied to `left` and `right`.
    public let op: Op

    /// Creates a challenge with explicit operands and operator.
    public init(left: Int, right: Int, op: Op) {
        self.left = left
        self.right = right
        self.op = op
    }

    /// Formatted prompt string suitable for displaying to users (e.g. `"14 + 19"`).
    public var prompt: String {
        "\(left) \(op.symbol) \(right)"
    }

    /// The correct answer for this challenge, saturating on `Int` overflow
    /// instead of trapping on extreme operands.
    public var expected: Int {
        switch op {
        case .plus:
            let (sum, overflow) = left.addingReportingOverflow(right)
            return overflow ? (left >= 0 ? .max : .min) : sum
        case .minus:
            let (difference, overflow) = left.subtractingReportingOverflow(right)
            return overflow ? (left >= 0 ? .max : .min) : difference
        case .times:
            let (product, overflow) = left.multipliedReportingOverflow(by: right)
            return overflow ? ((left >= 0) == (right >= 0) ? .max : .min) : product
        }
    }

    /// Supported operators for parental-gate challenges.
    public enum Op: String, Sendable, CaseIterable, Codable {
        case plus, minus, times

        /// A display-friendly symbol for the operation.
        public var symbol: String {
            switch self {
            case .plus: "+"
            case .minus: "\u{2212}"
            case .times: "\u{00D7}"
            }
        }
    }
}
