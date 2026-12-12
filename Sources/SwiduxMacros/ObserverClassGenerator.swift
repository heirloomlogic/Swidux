import SwiftSyntax
import SwiftSyntaxBuilder

func generateObserverClass(
    structName: String,
    properties: [ClassifiedProperty],
    accessLevel: String?,
    useExplicitClassAccess: Bool = true,
    availability: [String] = []
) -> DeclSyntax {
    let className = "\(unquotedIdentifier(structName))Observer"
    let accessPrefix = accessLevel.map { "\($0) " } ?? ""
    let effectiveClassPrefix = useExplicitClassAccess ? accessPrefix : ""

    let memberLines = properties.map { prop -> String in
        let isImmutable = prop.kind == .nested
        let binding = isImmutable ? "let" : "var"
        let access = memberAccessPrefix(structAccess: accessLevel, member: prop.accessLevel)
        let setter = isImmutable ? "" : leafSetterPrefix(structAccess: accessLevel, member: prop.accessLevel)
        return "    \(access)\(setter)\(binding) \(prop.name): \(prop.observerTypeName)"
    }.joined(separator: "\n")

    let memberwiseParams = properties.enumerated().map { index, prop -> String in
        switch prop.kind {
        case .nested:
            return "_ _swiduxValue\(index): \(prop.observerTypeName)"
        case .leaf:
            return "_ _swiduxValue\(index): @autoclosure () -> \(prop.observerTypeName)"
        }
    }.joined(separator: ", ")

    let initAssignments = properties.enumerated().map { index, prop in
        switch prop.kind {
        case .nested:
            return "        self.\(prop.name) = _swiduxValue\(index)"
        case .leaf:
            return "        self.\(prop.name) = _swiduxValue\(index)()"
        }
    }.joined(separator: "\n")

    let initializer: String? =
        properties.isEmpty
        ? nil
        : """
            fileprivate init(\(memberwiseParams)) {
        \(initAssignments)
            }
        """

    let availabilityBlock = availability.isEmpty ? "" : availability.joined(separator: "\n") + "\n"
    let body = [memberLines, initializer].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    let source = """
        \(availabilityBlock)@Observable
        @MainActor
        \(effectiveClassPrefix)final class \(className): Sendable {
        \(body)
        }
        """

    return DeclSyntax(stringLiteral: source)
}
