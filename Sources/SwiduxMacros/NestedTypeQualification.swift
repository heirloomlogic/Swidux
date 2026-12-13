import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

/// Diagnoses `private` nested types referenced in property types — even when
/// qualified or auto-qualified as `Struct.Nested` — because the generated peer
/// observer class cannot access `private` declarations inside `structDecl`.
/// Builds the unquoted type path from outermost enclosing container down to `structDecl`.
func enclosingTypePath(of structDecl: StructDeclSyntax, lexicalContext: [Syntax]) -> [String] {
    var path: [String] = []
    for node in lexicalContext.reversed() {
        if let decl = node.as(StructDeclSyntax.self) {
            path.append(unquotedIdentifier(decl.name.text))
        } else if let decl = node.as(EnumDeclSyntax.self) {
            path.append(unquotedIdentifier(decl.name.text))
        } else if let decl = node.as(ClassDeclSyntax.self) {
            path.append(unquotedIdentifier(decl.name.text))
        } else if let decl = node.as(ActorDeclSyntax.self) {
            path.append(unquotedIdentifier(decl.name.text))
        } else if let ext = node.as(ExtensionDeclSyntax.self),
            let chain = memberTypeIdentifierChain(ext.extendedType)
        {
            path.append(contentsOf: chain)
        }
    }
    path.append(unquotedIdentifier(structDecl.name.text))
    return path
}

func diagnosePrivateNestedTypes(
    of structDecl: StructDeclSyntax,
    in propertyTypes: [TypeSyntax],
    privateNestedTypeNames: Set<String>,
    enclosingPath: [String],
    in context: some MacroExpansionContext
) {
    guard !privateNestedTypeNames.isEmpty else { return }
    let structName = unquotedIdentifier(structDecl.name.text)
    let finder = PrivateNestedTypeFinder(
        enclosingPath: enclosingPath,
        privateTypeNames: privateNestedTypeNames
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
    privateNestedTypeNames: Set<String>
) {
    var nestedTypeNames: Set<String> = []
    var privateNestedTypeNames: Set<String> = []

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
                nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { privateNestedTypeNames.insert(name) }
            case .enumDecl(let decl):
                let name = unquotedIdentifier(decl.name.text)
                nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { privateNestedTypeNames.insert(name) }
            case .classDecl(let decl):
                let name = unquotedIdentifier(decl.name.text)
                nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { privateNestedTypeNames.insert(name) }
            case .actorDecl(let decl):
                let name = unquotedIdentifier(decl.name.text)
                nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { privateNestedTypeNames.insert(name) }
            case .protocolDecl(let decl):
                let name = unquotedIdentifier(decl.name.text)
                nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { privateNestedTypeNames.insert(name) }
            case .typeAliasDecl(let decl):
                let name = unquotedIdentifier(decl.name.text)
                nestedTypeNames.insert(name)
                if AccessLevel(decl.modifiers) == .private { privateNestedTypeNames.insert(name) }
            default:
                break
            }
        }
    }

    collect(from: structDecl.memberBlock.members)
    return (nestedTypeNames, privateNestedTypeNames)
}

private func memberTypeIdentifierChain(_ type: TypeSyntax) -> [String]? {
    if let identifier = type.as(IdentifierTypeSyntax.self) {
        guard identifier.genericArgumentClause == nil else { return nil }
        return [unquotedIdentifier(identifier.name.text)]
    }
    if let member = type.as(MemberTypeSyntax.self) {
        guard member.genericArgumentClause == nil,
            let baseChain = memberTypeIdentifierChain(member.baseType)
        else { return nil }
        return baseChain + [unquotedIdentifier(member.name.text)]
    }
    return nil
}

private func matchesEnclosingPath(_ baseType: TypeSyntax, enclosingPath: [String]) -> Bool {
    guard let chain = memberTypeIdentifierChain(baseType), !chain.isEmpty else {
        return false
    }
    if chain == ["Self"] {
        return true
    }
    guard chain.count <= enclosingPath.count else {
        return false
    }
    return enclosingPath.suffix(chain.count).elementsEqual(chain)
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
    private let enclosingPath: [String]
    private let privateTypeNames: Set<String>
    private(set) var hits: [(node: Syntax, name: String)] = []

    init(enclosingPath: [String], privateTypeNames: Set<String>) {
        self.enclosingPath = enclosingPath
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
            matchesEnclosingPath(node.baseType, enclosingPath: enclosingPath)
        {
            hits.append((Syntax(node), name))
        }
        return .visitChildren
    }
}
