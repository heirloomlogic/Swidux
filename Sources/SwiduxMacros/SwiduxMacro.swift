import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

/// Generates an `@Observable` companion class and `SwiduxObservable` conformance for state structs.
public struct SwiduxMacro {}

extension SwiduxMacro: PeerMacro {
    /// Generates the `@Observable` observer class as a peer of the annotated struct.
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        guard let structDecl = declaration.as(StructDeclSyntax.self) else {
            context.diagnose(
                Diagnostic(node: node, message: SwiduxDiagnostic.requiresStruct))
            return []
        }

        let unsupported = unsupportedStructDiagnostics(
            of: structDecl,
            macro: "Swidux",
            allowsFileScopedAccess: context.lexicalContext.isEmpty,
            lexicalContext: context.lexicalContext
        )
        guard unsupported.isEmpty else {
            for diagnostic in unsupported { context.diagnose(diagnostic) }
            return []
        }

        diagnoseSkippedStoredProperties(of: structDecl, includesLetBindings: false, in: context)
        let properties = classifyProperties(of: structDecl)

        // Driven off the classified properties, not every member, so the
        // diagnostic covers exactly the types and defaults that reach the peer.
        diagnoseUnqualifiedNestedTypes(
            of: structDecl,
            in: properties.map(\.typeSyntax),
            defaultValues: properties.compactMap(\.defaultValue),
            generatedDeclaration: "observer class",
            in: context
        )

        for member in structDecl.memberBlock.members {
            guard let varDecl = member.decl.as(VariableDeclSyntax.self),
                varDecl.bindingSpecifier.tokenKind == .keyword(.let), !isTypeMember(varDecl)
            else { continue }
            for binding in varDecl.bindings where binding.initializer == nil {
                context.diagnose(Diagnostic(node: binding, message: SwiduxDiagnostic.letRequiresDefault))
            }
        }

        for property in properties where property.isMarkedSlice {
            if property.kind != .nested {
                context.diagnose(
                    Diagnostic(node: property.typeSyntax, message: SwiduxDiagnostic.sliceRequiresNamedType))
            } else if unquotedIdentifier(property.name) == unquotedIdentifier(property.baseTypeName) {
                context.diagnose(
                    Diagnostic(
                        node: property.binding,
                        message: SwiduxDiagnostic.slicePropertyShadowsType(
                            name: unquotedIdentifier(property.name))
                    ))
            }
        }

        let accessLevel = peerAccessLevel(of: structDecl, in: context.lexicalContext)

        return [
            generateObserverClass(
                structName: structDecl.name.text,
                properties: properties,
                accessLevel: accessLevel
            )
        ]
    }
}

extension SwiduxMacro: ExtensionMacro {
    /// Generates the `SwiduxObservable` protocol conformance extension.
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        // The peer expansion reports why an unsupported struct gets nothing.
        guard let structDecl = declaration.as(StructDeclSyntax.self),
            unsupportedStructDiagnostics(
                of: structDecl,
                macro: "Swidux",
                allowsFileScopedAccess: context.lexicalContext.isEmpty,
                lexicalContext: context.lexicalContext
            ).isEmpty
        else {
            return []
        }

        let properties = classifyProperties(of: structDecl)
        let accessLevel = peerAccessLevel(of: structDecl, in: context.lexicalContext)
        return [
            generateConformanceExtension(
                typeName: type.trimmedDescription,
                properties: properties,
                keptLets: undefaultedLetNames(of: structDecl),
                accessLevel: accessLevel
            )
        ]
    }
}
