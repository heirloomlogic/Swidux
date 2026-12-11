import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

/// Diagnoses properties typed with one of the struct's *own* nested types spelled
/// by their bare name, `private` nested types, bare `static` member references in
/// default values, and `Self` in types or default values — attaching Fix-Its for
/// mechanical qualification.
func diagnoseUnqualifiedNestedTypes(
    of structDecl: StructDeclSyntax,
    in propertyTypes: [TypeSyntax],
    defaultValues: [ExprSyntax] = [],
    in context: some MacroExpansionContext
) {
    let structName = structDecl.name.text
    let collected = collectNestedDeclarations(of: structDecl)
    let finder = UnqualifiedNestedTypeFinder(
        nestedTypeNames: collected.nestedTypeNames,
        staticMemberNames: collected.staticMemberNames
    )
    for type in propertyTypes {
        finder.walk(type)
    }
    for value in defaultValues {
        finder.walk(value)
    }

    for reference in finder.references {
        let qualifiedNewNode: Syntax
        if let typeNode = reference.node.as(IdentifierTypeSyntax.self) {
            let member = MemberTypeSyntax(
                baseType: IdentifierTypeSyntax(name: .identifier(structName)),
                period: .periodToken(),
                name: .identifier(reference.rawTokenText),
                genericArgumentClause: typeNode.genericArgumentClause
            )
            .with(\.leadingTrivia, typeNode.leadingTrivia)
            .with(\.trailingTrivia, typeNode.trailingTrivia)
            qualifiedNewNode = Syntax(member)
        } else if let declRef = reference.node.as(DeclReferenceExprSyntax.self) {
            let qualifiedRef = DeclReferenceExprSyntax(
                baseName: .identifier(reference.rawTokenText),
                argumentNames: declRef.argumentNames
            )
            let member = MemberAccessExprSyntax(
                base: DeclReferenceExprSyntax(baseName: .identifier(structName)),
                period: .periodToken(),
                declName: qualifiedRef
            )
            .with(\.leadingTrivia, declRef.leadingTrivia)
            .with(\.trailingTrivia, declRef.trailingTrivia)
            qualifiedNewNode = Syntax(member)
        } else {
            let member = MemberAccessExprSyntax(
                base: DeclReferenceExprSyntax(baseName: .identifier(structName)),
                period: .periodToken(),
                declName: DeclReferenceExprSyntax(baseName: .identifier(reference.rawTokenText))
            )
            .with(\.leadingTrivia, reference.node.leadingTrivia)
            .with(\.trailingTrivia, reference.node.trailingTrivia)
            qualifiedNewNode = Syntax(member)
        }
        context.diagnose(
            Diagnostic(
                node: reference.node,
                message: SwiduxDiagnostic.unqualifiedNestedType(
                    name: reference.name,
                    enclosing: structName
                ),
                fixIt: FixIt(
                    message: SwiduxFixItMessage(
                        "Qualify with '\(structName).\(reference.rawTokenText)'",
                        id: "qualifyNestedType"
                    ),
                    changes: [.replace(oldNode: reference.node, newNode: qualifiedNewNode)]
                )
            ))
    }

    for reference in finder.staticReferences {
        let replacement = MemberAccessExprSyntax(
            base: DeclReferenceExprSyntax(baseName: .identifier(structName)),
            period: .periodToken(),
            declName: DeclReferenceExprSyntax(baseName: .identifier(reference.rawTokenText))
        )
        .with(\.leadingTrivia, reference.node.leadingTrivia)
        .with(\.trailingTrivia, reference.node.trailingTrivia)
        context.diagnose(
            Diagnostic(
                node: reference.node,
                message: SwiduxDiagnostic.unqualifiedStaticMember(
                    name: reference.name,
                    enclosing: structName
                ),
                fixIt: FixIt(
                    message: SwiduxFixItMessage(
                        "Qualify with '\(structName).\(reference.rawTokenText)'",
                        id: "qualifyStaticMember"
                    ),
                    changes: [.replace(oldNode: reference.node, newNode: Syntax(replacement))]
                )
            ))
    }

    for reference in finder.selfReferences {
        let replacement: Syntax
        if let typeNode = reference.as(IdentifierTypeSyntax.self) {
            replacement = Syntax(
                IdentifierTypeSyntax(name: .identifier(structName))
                    .with(\.leadingTrivia, typeNode.leadingTrivia)
                    .with(\.trailingTrivia, typeNode.trailingTrivia)
            )
        } else {
            replacement = Syntax(
                DeclReferenceExprSyntax(baseName: .identifier(structName))
                    .with(\.leadingTrivia, reference.leadingTrivia)
                    .with(\.trailingTrivia, reference.trailingTrivia)
            )
        }
        context.diagnose(
            Diagnostic(
                node: reference,
                message: SwiduxDiagnostic.selfInDefaultValue(
                    enclosing: structName
                ),
                fixIt: FixIt(
                    message: SwiduxFixItMessage("Replace 'Self' with '\(structName)'", id: "replaceSelf"),
                    changes: [.replace(oldNode: reference, newNode: replacement)]
                )
            ))
    }

    // Diagnose references to `private` nested types even when qualified as `Struct.Nested`.
    if !collected.privateNestedTypeNames.isEmpty {
        let privateFinder = PrivateNestedTypeFinder(
            structName: unquotedIdentifier(structName),
            privateTypeNames: collected.privateNestedTypeNames
        )
        for type in propertyTypes { privateFinder.walk(type) }
        for value in defaultValues { privateFinder.walk(value) }
        for hit in privateFinder.hits {
            context.diagnose(
                Diagnostic(
                    node: hit.node,
                    message: SwiduxDiagnostic.privateNestedType(
                        name: hit.name,
                        enclosing: unquotedIdentifier(structName)
                    )
                ))
        }
    }
}

private struct CollectedNestedDeclarations {
    var nestedTypeNames: Set<String> = []
    var privateNestedTypeNames: Set<String> = []
    var staticMemberNames: Set<String> = []
}

/// Collects nested types (including inside `#if` clauses) and `static` members
/// declared inside `structDecl`.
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
            case .variableDecl(let varDecl) where isTypeMember(varDecl):
                for binding in varDecl.bindings {
                    if let pattern = binding.pattern.as(IdentifierPatternSyntax.self) {
                        result.staticMemberNames.insert(unquotedIdentifier(pattern.identifier.text))
                    }
                }
            case .functionDecl(let funcDecl)
            where funcDecl.modifiers.contains(where: {
                $0.name.tokenKind == .keyword(.static) || $0.name.tokenKind == .keyword(.class)
            }):
                result.staticMemberNames.insert(unquotedIdentifier(funcDecl.name.text))
            default:
                break
            }
        }
    }

    collect(from: structDecl.memberBlock.members)
    return result
}

private final class UnqualifiedNestedTypeFinder: SyntaxVisitor {
    struct Reference {
        let node: Syntax
        let name: String
        let rawTokenText: String
    }

    private let nestedTypeNames: Set<String>
    private let staticMemberNames: Set<String>
    private(set) var references: [Reference] = []
    private(set) var staticReferences: [Reference] = []
    private(set) var selfReferences: [Syntax] = []

    init(nestedTypeNames: Set<String>, staticMemberNames: Set<String>) {
        self.nestedTypeNames = nestedTypeNames
        self.staticMemberNames = staticMemberNames
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: IdentifierTypeSyntax) -> SyntaxVisitorContinueKind {
        recordTypeOrExpr(node.name, at: Syntax(node), isExpression: false)
        return .visitChildren
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        if let memberAccess = node.parent?.as(MemberAccessExprSyntax.self), memberAccess.declName.id == node.id {
            return .visitChildren
        }
        recordTypeOrExpr(node.baseName, at: Syntax(node), isExpression: true)
        return .visitChildren
    }

    private func recordTypeOrExpr(_ token: TokenSyntax, at node: Syntax, isExpression: Bool) {
        if token.tokenKind == .keyword(.Self) {
            selfReferences.append(node)
            return
        }
        let rawText = token.text
        let unquoted = unquotedIdentifier(rawText)
        if nestedTypeNames.contains(unquoted) {
            references.append(Reference(node: node, name: unquoted, rawTokenText: rawText))
        } else if isExpression, staticMemberNames.contains(unquoted) {
            staticReferences.append(Reference(node: node, name: unquoted, rawTokenText: rawText))
        }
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

    override func visit(_ node: MemberTypeSyntax) -> SyntaxVisitorContinueKind {
        let name = unquotedIdentifier(node.name.text)
        if let base = node.baseType.as(IdentifierTypeSyntax.self),
            unquotedIdentifier(base.name.text) == structName,
            privateTypeNames.contains(name)
        {
            hits.append((Syntax(node), name))
        }
        return .visitChildren
    }

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        let name = unquotedIdentifier(node.declName.baseName.text)
        if let base = node.base?.as(DeclReferenceExprSyntax.self),
            unquotedIdentifier(base.baseName.text) == structName,
            privateTypeNames.contains(name)
        {
            hits.append((Syntax(node), name))
        }
        return .visitChildren
    }
}
