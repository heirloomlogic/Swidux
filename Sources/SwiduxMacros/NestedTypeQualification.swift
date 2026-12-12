import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

/// Diagnoses `private` nested types referenced in property types — even when
/// qualified or auto-qualified as `Struct.Nested` — because the generated peer
/// observer class cannot access `private` declarations inside `structDecl`.
func diagnosePrivateNestedTypes(
    of structDecl: StructDeclSyntax,
    in propertyTypes: [TypeSyntax],
    in context: some MacroExpansionContext
) {
    let collected = collectNestedDeclarations(of: structDecl)
    guard !collected.privateNestedTypeNames.isEmpty else { return }
    let structName = unquotedIdentifier(structDecl.name.text)
    let finder = PrivateNestedTypeFinder(
        structName: structName,
        privateTypeNames: collected.privateNestedTypeNames
    )
    for type in propertyTypes {
        finder.walk(type)
    }
    for hit in finder.hits {
        context.diagnose(
            Diagnostic(
                node: hit.node,
                message: SwiduxDiagnostic.privateNestedType(
                    name: hit.name,
                    enclosing: structName
                )
            ))
    }
}

/// Rewrites unqualified references to `structDecl`'s nested types and `Self`
/// inside `type` into `<StructName>.<NestedType>` so the peer observer class
/// resolves them cleanly outside `structDecl`.
func qualifyNestedTypes(
    in type: TypeSyntax,
    of structDecl: StructDeclSyntax,
    nestedTypeNames: Set<String>
) -> TypeSyntax {
    let rewriter = NestedTypeRewriter(
        structName: structDecl.name.text,
        nestedTypeNames: nestedTypeNames
    )
    return rewriter.rewrite(type).as(TypeSyntax.self) ?? type
}

/// Collects nested type names (including inside `#if` clauses) declared inside `structDecl`.
func collectNestedTypeDeclarations(
    of structDecl: StructDeclSyntax
) -> (
    nestedTypeNames: Set<String>,
    privateNestedTypeNames: Set<String>,
    nestedFunctionTypeAliases: Set<String>
) {
    let collected = collectNestedDeclarations(of: structDecl)
    let functionAliases = resolveFunctionTypeAliases(
        in: collected.typeAliases,
        structName: unquotedIdentifier(structDecl.name.text)
    )
    return (collected.nestedTypeNames, collected.privateNestedTypeNames, functionAliases)
}

private struct CollectedNestedDeclarations {
    var nestedTypeNames: Set<String> = []
    var privateNestedTypeNames: Set<String> = []
    var typeAliases: [String: [TypeSyntax]] = [:]
}

private func collectNestedDeclarations(of structDecl: StructDeclSyntax) -> CollectedNestedDeclarations {
    var result = CollectedNestedDeclarations()

    func collect(from members: MemberBlockItemListSyntax) {
        for member in members {
            if let ifConfig = member.decl.as(IfConfigDeclSyntax.self) {
                for clause in ifConfig.clauses {
                    if case .decls(let nestedMembers) = clause.elements {
                        collect(from: nestedMembers)
                    }
                }
                continue
            }
            switch member.decl.as(DeclSyntaxEnum.self) {
            case .structDecl(let decl):
                let name = unquotedIdentifier(decl.name.text)
                result.nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { result.privateNestedTypeNames.insert(name) }
            case .enumDecl(let decl):
                let name = unquotedIdentifier(decl.name.text)
                result.nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { result.privateNestedTypeNames.insert(name) }
            case .classDecl(let decl):
                let name = unquotedIdentifier(decl.name.text)
                result.nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { result.privateNestedTypeNames.insert(name) }
            case .actorDecl(let decl):
                let name = unquotedIdentifier(decl.name.text)
                result.nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { result.privateNestedTypeNames.insert(name) }
            case .typeAliasDecl(let decl):
                let name = unquotedIdentifier(decl.name.text)
                result.nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { result.privateNestedTypeNames.insert(name) }
                result.typeAliases[name, default: []].append(decl.initializer.value)
            default:
                break
            }
        }
    }

    collect(from: structDecl.memberBlock.members)
    return result
}

func isFunctionLikeType(
    _ type: TypeSyntax,
    structName: String,
    stopAtEscapingAttribute: Bool,
    isFunctionAlias: (String) -> Bool
) -> Bool {
    if type.is(FunctionTypeSyntax.self) {
        return true
    }
    if let tuple = type.as(TupleTypeSyntax.self),
        tuple.elements.count == 1,
        let only = tuple.elements.first,
        only.firstName == nil,
        only.secondName == nil
    {
        return isFunctionLikeType(
            only.type,
            structName: structName,
            stopAtEscapingAttribute: stopAtEscapingAttribute,
            isFunctionAlias: isFunctionAlias
        )
    }
    if let attributed = type.as(AttributedTypeSyntax.self) {
        if stopAtEscapingAttribute {
            let hasEscaping = attributed.attributes.contains { attr in
                guard case .attribute(let syntax) = attr else { return false }
                return syntax.attributeName.trimmedDescription == "escaping"
            }
            if hasEscaping {
                return false
            }
        }
        return isFunctionLikeType(
            attributed.baseType,
            structName: structName,
            stopAtEscapingAttribute: stopAtEscapingAttribute,
            isFunctionAlias: isFunctionAlias
        )
    }
    if let identifier = type.as(IdentifierTypeSyntax.self) {
        return isFunctionAlias(unquotedIdentifier(identifier.name.text))
    }
    if let member = type.as(MemberTypeSyntax.self),
        matchesEnclosingStructBase(member.baseType, structName: structName)
    {
        return isFunctionAlias(unquotedIdentifier(member.name.text))
    }
    return false
}

private func matchesEnclosingStructBase(_ baseType: TypeSyntax, structName: String) -> Bool {
    if let base = baseType.as(IdentifierTypeSyntax.self) {
        return base.name.tokenKind == .keyword(.Self) || unquotedIdentifier(base.name.text) == structName
    }
    if let base = baseType.as(MemberTypeSyntax.self) {
        return unquotedIdentifier(base.name.text) == structName
    }
    return false
}

private func resolveFunctionTypeAliases(
    in typeAliases: [String: [TypeSyntax]],
    structName: String
) -> Set<String> {
    var cache: [String: Bool] = [:]

    func isFunctionType(_ type: TypeSyntax, visiting: Set<String>) -> Bool {
        isFunctionLikeType(
            type,
            structName: structName,
            stopAtEscapingAttribute: false,
            isFunctionAlias: { isFunctionAlias($0, visiting: visiting) }
        )
    }

    func isFunctionAlias(_ name: String, visiting: Set<String>) -> Bool {
        if let cached = cache[name] { return cached }
        guard !visiting.contains(name), let defs = typeAliases[name], !defs.isEmpty else {
            return false
        }
        let nextVisiting = visiting.union([name])
        let result = defs.allSatisfy { isFunctionType($0, visiting: nextVisiting) }
        cache[name] = result
        return result
    }

    var resolved: Set<String> = []
    for name in typeAliases.keys where isFunctionAlias(name, visiting: []) {
        resolved.insert(name)
    }
    return resolved
}

private final class NestedTypeRewriter: SyntaxRewriter {
    private let structName: String
    private let nestedTypeNames: Set<String>

    init(structName: String, nestedTypeNames: Set<String>) {
        self.structName = structName
        self.nestedTypeNames = nestedTypeNames
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: IdentifierTypeSyntax) -> TypeSyntax {
        let visited = super.visit(node).as(IdentifierTypeSyntax.self) ?? node
        if visited.name.tokenKind == .keyword(.Self) {
            return TypeSyntax(
                IdentifierTypeSyntax(
                    name: .identifier(structName),
                    genericArgumentClause: visited.genericArgumentClause
                )
                .with(\.leadingTrivia, visited.leadingTrivia)
                .with(\.trailingTrivia, visited.trailingTrivia)
            )
        }
        let rawText = visited.name.text
        let unquoted = unquotedIdentifier(rawText)
        guard nestedTypeNames.contains(unquoted) else {
            return TypeSyntax(visited)
        }
        let member = MemberTypeSyntax(
            baseType: IdentifierTypeSyntax(name: .identifier(structName)),
            period: .periodToken(),
            name: .identifier(rawText),
            genericArgumentClause: visited.genericArgumentClause
        )
        .with(\.leadingTrivia, visited.leadingTrivia)
        .with(\.trailingTrivia, visited.trailingTrivia)
        return TypeSyntax(member)
    }
}

private final class PrivateNestedTypeFinder: SyntaxVisitor {
    private let structName: String
    private let privateTypeNames: Set<String>
    private(set) var hits: [(node: Syntax, name: String)] = []

    init(structName: String, privateTypeNames: Set<String>) {
        self.structName = structName
        self.privateTypeNames = privateTypeNames
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: IdentifierTypeSyntax) -> SyntaxVisitorContinueKind {
        let name = unquotedIdentifier(node.name.text)
        if privateTypeNames.contains(name) {
            hits.append((Syntax(node), name))
        }
        return .visitChildren
    }

    override func visit(_ node: MemberTypeSyntax) -> SyntaxVisitorContinueKind {
        let name = unquotedIdentifier(node.name.text)
        if privateTypeNames.contains(name),
            matchesEnclosingStructBase(node.baseType, structName: structName)
        {
            hits.append((Syntax(node), name))
        }
        return .visitChildren
    }
}
