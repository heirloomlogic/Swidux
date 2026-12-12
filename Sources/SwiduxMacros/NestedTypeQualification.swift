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
) -> (nestedTypeNames: Set<String>, privateNestedTypeNames: Set<String>) {
    let collected = collectNestedDeclarations(of: structDecl)
    return (collected.nestedTypeNames, collected.privateNestedTypeNames)
}

private struct CollectedNestedDeclarations {
    var nestedTypeNames: Set<String> = []
    var privateNestedTypeNames: Set<String> = []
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
            default:
                break
            }
        }
    }

    collect(from: structDecl.memberBlock.members)
    return result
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
        if privateTypeNames.contains(name) {
            if let base = node.baseType.as(IdentifierTypeSyntax.self),
                base.name.tokenKind == .keyword(.Self) || unquotedIdentifier(base.name.text) == structName
            {
                hits.append((Syntax(node), name))
            } else if let base = node.baseType.as(MemberTypeSyntax.self),
                unquotedIdentifier(base.name.text) == structName
            {
                hits.append((Syntax(node), name))
            }
        }
        return .visitChildren
    }
}
