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
            lexicalContext: context.lexicalContext
        )
        guard unsupported.isEmpty else {
            for diagnostic in unsupported { context.diagnose(diagnostic) }
            return []
        }

        diagnoseSkippedStoredProperties(of: structDecl, in: context)
        let properties = classifyProperties(of: structDecl)

        // Driven off the classified properties, not every member, so the
        // diagnostic covers exactly the types and defaults that reach the peer.
        diagnoseUnqualifiedNestedTypes(
            of: structDecl,
            in: properties.map(\.typeSyntax),
            defaultValues: properties.compactMap(\.defaultValue),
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

        let nestedSliceTypes = properties.filter { $0.kind == .nested }.map {
            (
                ownerName: unquotedIdentifier($0.name),
                root: rootIdentifier(of: $0.baseTypeName),
                full: $0.baseTypeName
            )
        }
        var seenPropNames: Set<String> = []
        for property in properties {
            let propIdentifier = unquotedIdentifier(property.name)
            seenPropNames.insert(propIdentifier)
            if property.isMarkedSlice {
                if property.kind != .nested {
                    context.diagnose(
                        Diagnostic(node: property.typeSyntax, message: SwiduxDiagnostic.sliceRequiresNamedType))
                } else if propIdentifier == unquotedIdentifier(property.baseTypeName) {
                    context.diagnose(
                        Diagnostic(
                            node: property.binding,
                            message: SwiduxDiagnostic.slicePropertyShadowsType(name: propIdentifier)
                        ))
                } else if propIdentifier == rootIdentifier(of: property.baseTypeName) {
                    context.diagnose(
                        Diagnostic(
                            node: property.binding,
                            message: SwiduxDiagnostic.propertyShadowsSliceType(
                                propertyName: propIdentifier,
                                typeName: property.baseTypeName
                            )
                        ))
                }
            }
            if propIdentifier == "_$observationRegistrar" || propIdentifier == "SwiduxRestore" {
                context.diagnose(
                    Diagnostic(
                        node: property.binding,
                        message: SwiduxDiagnostic.observationStorageCollision(name: propIdentifier)
                    ))
            }
        }

        for property in properties {
            let propIdentifier = unquotedIdentifier(property.name)
            if seenPropNames.contains("_\(propIdentifier)") {
                context.diagnose(
                    Diagnostic(
                        node: property.binding,
                        message: SwiduxDiagnostic.observationStorageCollision(name: "_\(propIdentifier)")
                    ))
            }
            if let collided = nestedSliceTypes.first(where: {
                $0.ownerName != propIdentifier && $0.root == propIdentifier
            }) {
                context.diagnose(
                    Diagnostic(
                        node: property.binding,
                        message: SwiduxDiagnostic.propertyShadowsSliceType(
                            propertyName: propIdentifier,
                            typeName: collided.full
                        )
                    ))
            }
        }

        let accessLevel = peerAccessLevel(of: structDecl, in: context.lexicalContext)
        let extAccess =
            context.lexicalContext.first?.as(ExtensionDeclSyntax.self).flatMap { AccessLevel($0.modifiers) }
        let useExplicitClassAccess: Bool =
            if let extAccess, let resolved = AccessLevel(keyword: accessLevel), extAccess == resolved {
                false
            } else {
                true
            }
        let availability = availabilityAttributes(
            of: structDecl,
            lexicalContext: context.lexicalContext,
            includeEnclosingContainers: false
        )

        return [
            generateObserverClass(
                structName: structDecl.name.text,
                properties: properties,
                accessLevel: accessLevel,
                useExplicitClassAccess: useExplicitClassAccess,
                availability: availability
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
                lexicalContext: context.lexicalContext
            ).isEmpty
        else {
            return []
        }

        let properties = classifyProperties(of: structDecl)
        let accessLevel = peerAccessLevel(of: structDecl, in: context.lexicalContext)
        let availability = availabilityAttributes(
            of: structDecl,
            lexicalContext: context.lexicalContext,
            includeEnclosingContainers: true
        )
        guard
            let ext = generateConformanceExtension(
                typeName: type.trimmedDescription,
                properties: properties,
                keptLets: undefaultedLetNames(of: structDecl),
                accessLevel: accessLevel,
                availability: availability
            )
        else { return [] }
        return [ext]
    }
}
