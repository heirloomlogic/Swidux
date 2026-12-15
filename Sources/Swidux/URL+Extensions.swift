public import Foundation

extension URL {
    /// Creates a URL from a compile-time-known string literal.
    ///
    /// Taking `StaticString` rejects runtime string interpolation at the type
    /// level so hardcoded URLs do not need a `URL(string: ...)!` force-unwrap.
    /// Traps with `preconditionFailure` if the literal cannot be parsed — an
    /// invalid static URL is a programmer error.
    ///
    /// - Parameter string: A compile-time string literal representing a valid URL.
    public nonisolated init(static string: StaticString) {
        guard let url = URL(string: "\(string)") else {
            preconditionFailure("Invalid static URL: \(string)")
        }
        self = url
    }
}
