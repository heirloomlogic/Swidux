import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

/// Diagnoses stored properties the classifier would silently skip — a missing
/// type annotation, a combined (multi-binding) or tuple-pattern declaration, or
/// a declaration inside `#if` — and `lazy` ones the generated code can't read.
func diagnoseSkippedStoredProperties(
    of structDecl: StructDeclSyntax,
    in context: some MacroExpansionContext
) {
    for member in structDecl.memberBlock.members {
        if let ifConfig = member.decl.as(IfConfigDeclSyntax.self) {
            diagnoseStoredProperties(in: ifConfig, in: context)
            continue
        }
        guard let varDecl = member.decl.as(VariableDeclSyntax.self),
            isStoredInstanceProperty(varDecl, includingLets: true),
            let first = varDecl.bindings.first
        else { continue }

        if varDecl.bindings.count > 1 {
            context.diagnose(
                Diagnostic(node: varDecl, message: SwiduxDiagnostic.singleBindingPerDeclaration))
            continue
        }
        if !first.pattern.is(IdentifierPatternSyntax.self) {
            context.diagnose(
                Diagnostic(node: first.pattern, message: SwiduxDiagnostic.requiresIdentifierPattern))
            continue
        }
        if isLazy(varDecl) {
            context.diagnose(Diagnostic(node: varDecl, message: SwiduxDiagnostic.lazyStoredProperty))
            continue
        }
        if first.typeAnnotation == nil {
            context.diagnose(
                Diagnostic(node: first, message: SwiduxDiagnostic.requiresTypeAnnotation))
        }
        if varDecl.bindingSpecifier.tokenKind == .keyword(.let),
            let pattern = first.pattern.as(IdentifierPatternSyntax.self),
            let initializer = first.initializer,
            !isCompileTimeConstantLiteral(initializer.value)
        {
            context.diagnose(
                Diagnostic(
                    node: initializer.value,
                    message: SwiduxDiagnostic.nonLiteralConstantDefault(
                        name: unquotedIdentifier(pattern.identifier.text))))
        }
    }
}

/// Whether `expr` is a pure compile-time literal expression with no runtime calls,
/// member accesses, or string interpolations that could produce fresh values on restore.
func isCompileTimeConstantLiteral(_ expr: ExprSyntax) -> Bool {
    if expr.is(BooleanLiteralExprSyntax.self)
        || expr.is(IntegerLiteralExprSyntax.self)
        || expr.is(FloatLiteralExprSyntax.self)
        || expr.is(NilLiteralExprSyntax.self)
    {
        return true
    }
    if let stringLiteral = expr.as(StringLiteralExprSyntax.self) {
        return stringLiteral.segments.allSatisfy { $0.is(StringSegmentSyntax.self) }
    }
    if let prefix = expr.as(PrefixOperatorExprSyntax.self) {
        let op = prefix.operator.tokenKind
        if op == .prefixOperator("-") || op == .prefixOperator("+") {
            return prefix.expression.is(IntegerLiteralExprSyntax.self)
                || prefix.expression.is(FloatLiteralExprSyntax.self)
        }
        if op == .prefixOperator("!") {
            return prefix.expression.is(BooleanLiteralExprSyntax.self)
        }
        return false
    }
    if let array = expr.as(ArrayExprSyntax.self) {
        return array.elements.allSatisfy { isCompileTimeConstantLiteral($0.expression) }
    }
    if let dict = expr.as(DictionaryExprSyntax.self) {
        switch dict.content {
        case .colon:
            return true
        case .elements(let list):
            return list.allSatisfy {
                isCompileTimeConstantLiteral($0.key) && isCompileTimeConstantLiteral($0.value)
            }
        }
    }
    if let tuple = expr.as(TupleExprSyntax.self) {
        return tuple.elements.allSatisfy { isCompileTimeConstantLiteral($0.expression) }
    }
    return false
}

/// Flags every stored property declared under `#if`, at any depth.
private func diagnoseStoredProperties(
    in ifConfig: IfConfigDeclSyntax,
    in context: some MacroExpansionContext
) {
    for clause in ifConfig.clauses {
        guard case .decls(let members) = clause.elements else { continue }
        for member in members {
            if let nested = member.decl.as(IfConfigDeclSyntax.self) {
                diagnoseStoredProperties(in: nested, in: context)
            } else if let varDecl = member.decl.as(VariableDeclSyntax.self),
                isStoredInstanceProperty(varDecl, includingLets: true)
            {
                context.diagnose(
                    Diagnostic(node: varDecl, message: SwiduxDiagnostic.storedPropertyInIfConfig))
            }
        }
    }
}

/// Whether `varDecl` declares instance storage that is neither type-level nor
/// computed.
func isStoredInstanceProperty(_ varDecl: VariableDeclSyntax, includingLets: Bool) -> Bool {
    let keyword = varDecl.bindingSpecifier.tokenKind
    guard keyword == .keyword(.var) || (includingLets && keyword == .keyword(.let)),
        !isTypeMember(varDecl)
    else { return false }
    return varDecl.bindings.contains(where: isStoredBinding)
}

/// Strips surrounding backticks from a single Swift identifier token.
func unquotedIdentifier(_ text: String) -> String {
    guard text.hasPrefix("`"), text.hasSuffix("`"), text.count >= 2 else {
        return text
    }
    return String(text.dropFirst().dropLast())
}

/// Appends a type-name suffix (`Observer`) to a potentially qualified
/// type name, stripping backticks only from the trailing identifier while
/// preserving any on earlier qualifiers.
func suffixedTypeName(_ typeName: String, suffix: String) -> String {
    guard let dotIndex = typeName.lastIndex(of: ".") else {
        return "\(unquotedIdentifier(typeName))\(suffix)"
    }
    let qualifier = typeName[...dotIndex]
    let rawTrailing = typeName[typeName.index(after: dotIndex)...]
    let trimmedStart = rawTrailing.drop(while: \.isWhitespace)
    let trailing = String(trimmedStart.reversed().drop(while: \.isWhitespace).reversed())
    return "\(qualifier)\(unquotedIdentifier(trailing))\(suffix)"
}

/// Returns the root (leftmost) unquoted identifier of a potentially qualified
/// type name (`"Feature"` for `"Feature.ChildState"`).
func rootIdentifier(of typeName: String) -> String {
    guard let dotIndex = typeName.firstIndex(of: ".") else {
        return unquotedIdentifier(typeName)
    }
    let prefix = typeName[..<dotIndex]
    let trimmedStart = prefix.drop(while: \.isWhitespace)
    let trimmed = String(trimmedStart.reversed().drop(while: \.isWhitespace).reversed())
    return unquotedIdentifier(trimmed)
}

/// Returns the trailing marker name of `attribute`, supporting both unqualified
/// (`@Slice`) and module-qualified (`@Swidux.Slice`) spellings.
func attributeMarkerName(_ attribute: AttributeSyntax) -> String? {
    if let identifier = attribute.attributeName.as(IdentifierTypeSyntax.self) {
        return unquotedIdentifier(identifier.name.text)
    }
    if let member = attribute.attributeName.as(MemberTypeSyntax.self),
        let base = member.baseType.as(IdentifierTypeSyntax.self),
        base.genericArgumentClause == nil,
        unquotedIdentifier(base.name.text) == "Swidux"
    {
        return unquotedIdentifier(member.name.text)
    }
    return nil
}

/// Whether `attribute` is an `@available(...)` attribute.
func isAvailableAttribute(_ attribute: AttributeSyntax) -> Bool {
    if let identifier = attribute.attributeName.as(IdentifierTypeSyntax.self) {
        return unquotedIdentifier(identifier.name.text) == "available"
    }
    return false
}

/// Whether `attribute` explicitly applies `@MainActor`.
func isMainActorAttribute(_ attribute: AttributeSyntax) -> Bool {
    if let identifier = attribute.attributeName.as(IdentifierTypeSyntax.self) {
        return unquotedIdentifier(identifier.name.text) == "MainActor"
    }
    if let member = attribute.attributeName.as(MemberTypeSyntax.self) {
        return unquotedIdentifier(member.name.text) == "MainActor"
    }
    return false
}

/// Collects `@available(...)` attribute strings from enclosing containers and
/// `structDecl` (for file-scope declarations) or `structDecl` alone (for nested peers).
func availabilityAttributes(
    of structDecl: StructDeclSyntax,
    lexicalContext: [Syntax],
    includeEnclosingContainers: Bool
) -> [String] {
    var result: [String] = []
    var seen: Set<String> = []
    func collect(_ list: AttributeListSyntax) {
        for elem in list {
            guard case .attribute(let attr) = elem, isAvailableAttribute(attr) else { continue }
            let text = attr.trimmedDescription
            if seen.insert(text).inserted {
                result.append(text)
            }
        }
    }
    if includeEnclosingContainers {
        for container in lexicalContext.reversed().compactMap({ $0.asProtocol((any DeclGroupSyntax).self) }) {
            collect(container.attributes)
        }
    }
    collect(structDecl.attributes)
    return result
}

/// Whether a declaration is `lazy`.
func isLazy(_ varDecl: VariableDeclSyntax) -> Bool {
    varDecl.modifiers.contains { $0.name.tokenKind == .keyword(.lazy) }
}

/// Whether a declaration is type-level (`static`/`class`) rather than instance
/// state.
func isTypeMember(_ varDecl: VariableDeclSyntax) -> Bool {
    varDecl.modifiers.contains { modifier in
        modifier.name.tokenKind == .keyword(.static) || modifier.name.tokenKind == .keyword(.class)
    }
}

/// Whether a binding stores its value: it has no accessor block, or one made up
/// only of `willSet`/`didSet` observers.
func isStoredBinding(_ binding: PatternBindingSyntax) -> Bool {
    guard let accessorBlock = binding.accessorBlock else { return true }
    guard case .accessors(let accessors) = accessorBlock.accessors else { return false }
    return accessors.allSatisfy { accessor in
        accessor.accessorSpecifier.tokenKind == .keyword(.willSet)
            || accessor.accessorSpecifier.tokenKind == .keyword(.didSet)
    }
}

enum PropertyKind {
    case leaf
    case nested
}

struct ClassifiedProperty {
    let name: String
    let typeSyntax: TypeSyntax
    let observerTypeSyntax: TypeSyntax
    let kind: PropertyKind
    let isConstant: Bool
    let defaultValue: ExprSyntax?
    let binding: PatternBindingSyntax
    let isMarkedSlice: Bool
    let accessLevel: AccessLevel?
    let isUsableFromInline: Bool

    var observerTypeName: String {
        switch kind {
        case .nested:
            return "\(baseTypeName).Observer"
        case .leaf:
            return observerTypeSyntax.trimmedDescription
        }
    }

    var baseTypeName: String {
        if let identifier = observerTypeSyntax.as(IdentifierTypeSyntax.self) {
            return identifier.name.text
        }
        return observerTypeSyntax.trimmedDescription
    }
}

func classifyProperties(
    of structDecl: StructDeclSyntax,
    nestedTypeNames: Set<String>? = nil
) -> [ClassifiedProperty] {
    let resolvedNestedTypeNames =
        nestedTypeNames ?? collectNestedTypeDeclarations(of: structDecl).nestedTypeNames
    return structDecl.memberBlock.members.compactMap { member -> ClassifiedProperty? in
        guard let varDecl = member.decl.as(VariableDeclSyntax.self) else { return nil }
        let keyword = varDecl.bindingSpecifier.tokenKind
        guard keyword == .keyword(.var) || keyword == .keyword(.let),
            !isTypeMember(varDecl),
            !isLazy(varDecl),
            varDecl.bindings.count == 1,
            let binding = varDecl.bindings.first,
            isStoredBinding(binding),
            let pattern = binding.pattern.as(IdentifierPatternSyntax.self),
            let typeAnnotation = binding.typeAnnotation
        else { return nil }

        let isConstant = keyword == .keyword(.let)
        let defaultValue = binding.initializer?.value
        if isConstant, let defaultValue, !isCompileTimeConstantLiteral(defaultValue) {
            return nil
        }

        let name = pattern.identifier.text
        let typeSyntax = typeAnnotation.type
        let observerTypeSyntax = qualifyNestedTypes(
            in: typeSyntax,
            of: structDecl,
            nestedTypeNames: resolvedNestedTypeNames
        )

        let hasNested = varDecl.attributes.contains { attr in
            guard case .attribute(let attrSyntax) = attr else { return false }
            return attributeMarkerName(attrSyntax) == "Slice"
        }

        return ClassifiedProperty(
            name: name,
            typeSyntax: typeSyntax,
            observerTypeSyntax: observerTypeSyntax,
            kind: !isConstant && hasNested && isDirectlyNamedType(typeSyntax) ? .nested : .leaf,
            isConstant: isConstant,
            defaultValue: defaultValue,
            binding: binding,
            isMarkedSlice: hasNested,
            accessLevel: AccessLevel(varDecl.modifiers),
            isUsableFromInline: hasUsableFromInlineAttribute(varDecl.attributes)
        )
    }
}

/// Diagnostics for struct shapes `@Swidux` can't generate peers for.
func unsupportedStructDiagnostics(
    of structDecl: StructDeclSyntax,
    lexicalContext: [Syntax] = []
) -> [Diagnostic] {
    var diagnostics: [Diagnostic] = []
    if structDecl.name.presence == .missing || structDecl.name.text.isEmpty {
        diagnostics.append(Diagnostic(node: structDecl.structKeyword, message: SwiduxDiagnostic.requiresStruct))
        return diagnostics
    }
    if let generics = structDecl.genericParameterClause {
        diagnostics.append(Diagnostic(node: generics, message: SwiduxDiagnostic.genericStruct))
    }
    for contextNode in lexicalContext {
        guard let declGroup = contextNode.asProtocol((any DeclGroupSyntax).self) else {
            diagnostics.append(
                Diagnostic(node: structDecl.structKeyword, message: SwiduxDiagnostic.localScopeStruct))
            break
        }
        if let genericClause = declGroup.as(StructDeclSyntax.self)?.genericParameterClause {
            diagnostics.append(Diagnostic(node: genericClause, message: SwiduxDiagnostic.enclosingGenericContainer))
        } else if let genericClause = declGroup.as(ClassDeclSyntax.self)?.genericParameterClause {
            diagnostics.append(Diagnostic(node: genericClause, message: SwiduxDiagnostic.enclosingGenericContainer))
        } else if let genericClause = declGroup.as(ActorDeclSyntax.self)?.genericParameterClause {
            diagnostics.append(Diagnostic(node: genericClause, message: SwiduxDiagnostic.enclosingGenericContainer))
        } else if let genericClause = declGroup.as(EnumDeclSyntax.self)?.genericParameterClause {
            diagnostics.append(Diagnostic(node: genericClause, message: SwiduxDiagnostic.enclosingGenericContainer))
        } else if let ext = declGroup.as(ExtensionDeclSyntax.self), let whereClause = ext.genericWhereClause {
            diagnostics.append(Diagnostic(node: whereClause, message: SwiduxDiagnostic.enclosingGenericContainer))
        }
    }
    for attr in structDecl.attributes {
        if case .attribute(let attrSyntax) = attr, isMainActorAttribute(attrSyntax) {
            diagnostics.append(Diagnostic(node: attrSyntax, message: SwiduxDiagnostic.mainActorIsolatedStruct))
        }
    }
    if !lexicalContext.isEmpty,
        let modifier = structDecl.modifiers.first(where: { $0.name.tokenKind == .keyword(.private) })
    {
        let replacement = DeclModifierSyntax(name: .keyword(.fileprivate))
            .with(\.leadingTrivia, modifier.leadingTrivia)
            .with(\.trailingTrivia, modifier.trailingTrivia)
        diagnostics.append(
            Diagnostic(
                node: modifier,
                message: SwiduxDiagnostic.restrictedAccessStruct,
                fixIt: FixIt(
                    message: SwiduxFixItMessage("Change 'private' to 'fileprivate'", id: "widenToFileprivate"),
                    changes: [.replace(oldNode: Syntax(modifier), newNode: Syntax(replacement))]
                )
            ))
    }
    let containers = lexicalContext.compactMap { $0.asProtocol((any DeclGroupSyntax).self) }
    if containers.dropLast().contains(where: { AccessLevel($0.modifiers) == .private }) {
        diagnostics.append(
            Diagnostic(
                node: structDecl.structKeyword,
                message: SwiduxDiagnostic.restrictedAccessContainer
            ))
    }
    return diagnostics
}

/// Whether `type` names a type directly — `UIState` or `Feature.UIState` — so
/// `Type.Observer` names its observer class.
func isDirectlyNamedType(_ type: TypeSyntax) -> Bool {
    if let identifier = type.as(IdentifierTypeSyntax.self) {
        return identifier.genericArgumentClause == nil
    }
    if let member = type.as(MemberTypeSyntax.self) {
        return member.genericArgumentClause == nil && isDirectlyNamedType(member.baseType)
    }
    return false
}
