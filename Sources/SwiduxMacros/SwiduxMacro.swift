import SwiftDiagnostics
public import SwiftSyntax
public import SwiftSyntaxMacros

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
        let nestedDeclarations = collectNestedTypeDeclarations(of: structDecl)
        let properties = classifyProperties(
            of: structDecl,
            nestedTypeNames: nestedDeclarations.nestedTypeNames
        )

        diagnosePrivateNestedTypes(
            of: structDecl,
            in: properties.map(\.typeSyntax),
            privateNestedTypeNames: nestedDeclarations.privateNestedTypeNames,
            enclosingPath: enclosingTypePath(of: structDecl, lexicalContext: context.lexicalContext),
            in: context
        )

        var seenPropNames: Set<String> = []
        for property in properties {
            let propIdentifier = unquotedIdentifier(property.name)
            seenPropNames.insert(propIdentifier)
            if property.isMarkedSlice && !property.isConstant && property.kind != .nested {
                context.diagnose(
                    Diagnostic(node: property.typeSyntax, message: SwiduxDiagnostic.sliceRequiresNamedType))
            }
            if propIdentifier == "_$observationRegistrar" || propIdentifier == "_SwiduxRestore" {
                context.diagnose(
                    Diagnostic(
                        node: property.binding,
                        message: SwiduxDiagnostic.observationStorageCollision(name: propIdentifier)
                    ))
            }
        }

        let accessLevel = peerAccessLevel(of: structDecl, in: context.lexicalContext)
        let isUsableFromInline = requiresUsableFromInline(
            of: structDecl,
            in: context.lexicalContext,
            resolvedAccessLevel: accessLevel
        )

        for property in properties {
            let propIdentifier = unquotedIdentifier(property.name)
            let usesComputedBacking =
                isBacktickedIdentifier(property.name)
                || propertyRequiresUsableFromInline(
                    property,
                    structAccess: accessLevel,
                    structIsUsableFromInline: isUsableFromInline
                )
            // Leaves using `_swiduxBacking<N>` (backticked or `@usableFromInline`) are emitted as
            // computed properties rather than `@ObservationTracked` stored properties, so `_<name>`
            // does not collide with them.
            if property.kind == .leaf,
                !usesComputedBacking,
                seenPropNames.contains("_\(propIdentifier)")
            {
                context.diagnose(
                    Diagnostic(
                        node: property.binding,
                        message: SwiduxDiagnostic.observationStorageCollision(name: "_\(propIdentifier)")
                    ))
            }
        }
        let extAccess =
            context.lexicalContext.first?.as(ExtensionDeclSyntax.self).flatMap { AccessLevel($0.modifiers) }
        let containerCount = context.lexicalContext.count { $0.isProtocol((any DeclGroupSyntax).self) }
        let effectiveExtAccess = extAccess.map { containerCount == 1 && $0 == .private ? .fileprivate : $0 }
        let useExplicitClassAccess: Bool =
            if let effectiveExtAccess,
                let resolved = AccessLevel(keyword: accessLevel),
                effectiveExtAccess == resolved
            {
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
                isUsableFromInline: isUsableFromInline,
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

        let properties = classifyProperties(of: structDecl, nestedTypeNames: [])
        let accessLevel = peerAccessLevel(of: structDecl, in: context.lexicalContext)
        let isUsableFromInline = requiresUsableFromInline(
            of: structDecl,
            in: context.lexicalContext,
            resolvedAccessLevel: accessLevel
        )
        let availability = availabilityAttributes(
            of: structDecl,
            lexicalContext: context.lexicalContext,
            includeEnclosingContainers: true
        )
        guard
            let ext = generateConformanceExtension(
                typeName: type.trimmedDescription,
                properties: properties,
                accessLevel: accessLevel,
                isUsableFromInline: isUsableFromInline,
                availability: availability,
                conformsToSwiduxObservable: !protocols.isEmpty
            )
        else { return [] }
        return [ext]
    }
}
