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
        let binding = prop.kind == .nested ? "let" : "var"
        let access = memberAccessPrefix(structAccess: accessLevel, member: prop.accessLevel)
        let setter =
            prop.kind == .nested
            ? ""
            : setterAccessPrefix(
                structAccess: accessLevel,
                member: prop.accessLevel,
                setter: prop.setterAccessLevel
            )
        return "    \(access)\(setter)\(binding) \(prop.name): \(prop.observerTypeName)"
    }.joined(separator: "\n")

    let defaultInitializerExpr: (ClassifiedProperty) -> String? = { prop in
        if let defaultValue = prop.defaultValue {
            switch prop.kind {
            case .nested:
                return "\(prop.baseTypeName).makeObserver(from: \(defaultValue.trimmedDescription))"
            case .leaf:
                return defaultValue.trimmedDescription
            }
        }
        if prop.kind == .leaf, isOptionalType(prop.typeSyntax) {
            return "nil"
        }
        return nil
    }

    let memberwiseAccess = initializerAccessPrefix(
        structAccess: accessLevel,
        members: properties.map(\.accessLevel)
    )
    let needsSeparatedForFileScopeDefaults =
        (accessLevel == nil || accessLevel == "internal")
        && properties.contains { prop in
            guard prop.defaultValue.map(containsBareIdentifierReference) == true else { return false }
            return memberwiseAccess.isEmpty || memberwiseAccess == "internal "
        }
    let requiresSeparatedInitializers =
        accessLevel == "public" || accessLevel == "package" || needsSeparatedForFileScopeDefaults

    let memberwiseParams = properties.map { prop -> String in
        let typeName = parameterTypeName(for: prop)
        if !requiresSeparatedInitializers, let defaultExpr = defaultInitializerExpr(prop) {
            return "\(prop.name): \(typeName) = \(defaultExpr)"
        }
        return "\(prop.name): \(typeName)"
    }.joined(separator: ", ")

    let initAssignments = properties.map { prop in
        "        self.\(prop.name) = \(prop.name)"
    }.joined(separator: "\n")

    let memberwiseInitializer = """
            \(memberwiseAccess)init(\(memberwiseParams)) {
        \(initAssignments)
            }
        """

    let defaultAssignments = properties.compactMap { prop -> String? in
        defaultInitializerExpr(prop).map { "        self.\(prop.name) = \($0)" }
    }
    let zeroArgAccess = (accessLevel == "public" || accessLevel == "package") ? accessPrefix : memberwiseAccess
    let defaultInitializer: String? =
        requiresSeparatedInitializers && defaultAssignments.count == properties.count
        ? """
            \(zeroArgAccess)init() {
        \(defaultAssignments.joined(separator: "\n"))
            }
        """
        : nil
    let initializers = [defaultInitializer, properties.isEmpty ? nil : memberwiseInitializer]
        .compactMap { $0 }
        .joined(separator: "\n\n")

    let availabilityBlock = availability.isEmpty ? "" : availability.joined(separator: "\n") + "\n"
    let body = [memberLines, initializers].filter { !$0.isEmpty }.joined(separator: "\n\n")
    let source = """
        \(availabilityBlock)@Observable
        @MainActor
        \(effectiveClassPrefix)final class \(className): Sendable {
        \(body)
        }
        """

    return DeclSyntax(stringLiteral: source)
}

private func isOptionalType(_ type: TypeSyntax) -> Bool {
    type.is(OptionalTypeSyntax.self) || type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self)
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

/// Detects bare identifier expressions in a default value (e.g. a `private let`
/// constant or `private func` at file scope) that cannot appear inside an
/// `internal` initializer's default-argument expression.
private func containsBareIdentifierReference(_ expr: ExprSyntax) -> Bool {
    final class Visitor: SyntaxVisitor {
        var found = false

        override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
            if let member = node.parent?.as(MemberAccessExprSyntax.self) {
                if member.declName.id == node.id {
                    return .visitChildren
                }
                if member.base?.id == node.id,
                    let firstChar = unquotedIdentifier(node.baseName.text).first,
                    firstChar.isUppercase
                {
                    return .visitChildren
                }
            }
            if let call = node.parent?.as(FunctionCallExprSyntax.self),
                call.calledExpression.id == node.id,
                let firstChar = unquotedIdentifier(node.baseName.text).first,
                firstChar.isUppercase
            {
                return .visitChildren
            }
            if node.baseName.tokenKind != .keyword(.Self) {
                found = true
            }
            return .visitChildren
        }
    }
    let visitor = Visitor(viewMode: .sourceAccurate)
    visitor.walk(expr)
    return visitor.found
}
