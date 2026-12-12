import SwiftSyntax
import SwiftSyntaxBuilder

func generateObserverClass(
    structName: String,
    properties: [ClassifiedProperty],
    accessLevel: String?,
    useExplicitClassAccess: Bool = true,
    availability: [String] = [],
    nestedFunctionTypeAliases: Set<String> = []
) -> DeclSyntax {
    let className = "\(unquotedIdentifier(structName))Observer"
    let unquotedStructName = unquotedIdentifier(structName)
    let accessPrefix = accessLevel.map { "\($0) " } ?? ""
    let effectiveClassPrefix = useExplicitClassAccess ? accessPrefix : ""

    let memberLines = properties.map { prop -> String in
        let isImmutable = prop.kind == .nested
        let binding = isImmutable ? "let" : "var"
        let access = memberAccessPrefix(structAccess: accessLevel, member: prop.accessLevel)
        let setter = isImmutable ? "" : leafSetterPrefix(structAccess: accessLevel, member: prop.accessLevel)
        return "    \(access)\(setter)\(binding) \(prop.name): \(prop.observerTypeName)"
    }.joined(separator: "\n")

    let memberwiseParams = properties.map { prop -> String in
        "\(prop.name): \(parameterTypeName(for: prop, structName: unquotedStructName, nestedFunctionTypeAliases: nestedFunctionTypeAliases))"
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

private func parameterTypeName(
    for prop: ClassifiedProperty,
    structName: String,
    nestedFunctionTypeAliases: Set<String>
) -> String {
    let base = prop.observerTypeName
    guard prop.kind == .leaf else { return base }
    let escapes = needsEscaping(
        prop.typeSyntax,
        structName: structName,
        nestedFunctionTypeAliases: nestedFunctionTypeAliases
    )
    return escapes ? "@escaping \(base)" : base
}

private func needsEscaping(
    _ type: TypeSyntax,
    structName: String,
    nestedFunctionTypeAliases: Set<String>
) -> Bool {
    isFunctionLikeType(
        type,
        structName: structName,
        stopAtEscapingAttribute: true,
        isFunctionAlias: { nestedFunctionTypeAliases.contains($0) }
    )
}
