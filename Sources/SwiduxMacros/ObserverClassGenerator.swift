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
        let isImmutable = prop.kind == .nested || prop.isConstant
        let binding = isImmutable ? "let" : "var"
        let access = memberAccessPrefix(structAccess: accessLevel, member: prop.accessLevel)
        let setter = isImmutable ? "" : leafSetterPrefix(structAccess: accessLevel, member: prop.accessLevel)
        return "    \(access)\(setter)\(binding) \(prop.name): \(prop.observerTypeName)"
    }.joined(separator: "\n")

    let memberwiseParams = properties.map { prop -> String in
        "\(prop.name): \(parameterTypeName(for: prop))"
    }.joined(separator: ", ")

    let initAssignments = properties.map { prop in
        "        self.\(prop.name) = \(prop.name)"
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

private func parameterTypeName(for prop: ClassifiedProperty) -> String {
    let base = prop.observerTypeName
    guard prop.kind == .leaf else { return base }
    if prop.typeSyntax.is(FunctionTypeSyntax.self) {
        return "@escaping \(base)"
    }
    if let attributed = prop.typeSyntax.as(AttributedTypeSyntax.self),
        attributed.baseType.is(FunctionTypeSyntax.self)
    {
        let hasEscaping = attributed.attributes.contains { attr in
            guard case .attribute(let syntax) = attr else { return false }
            return syntax.attributeName.trimmedDescription == "escaping"
        }
        if !hasEscaping {
            return "@escaping \(base)"
        }
    }
    return base
}
