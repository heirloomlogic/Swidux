import SwiftDiagnostics
public import SwiftSyntax
public import SwiftSyntaxMacros

/// Marker macro for properties whose type is itself a `@Swidux` struct.
public struct SliceMacro: PeerMacro {
    /// Validates that `@Slice` is placed on a stored instance `var` property
    /// and emits no peer declarations.
    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        guard let varDecl = declaration.as(VariableDeclSyntax.self),
            varDecl.bindingSpecifier.tokenKind == .keyword(.var),
            !isTypeMember(varDecl),
            !isLazy(varDecl),
            varDecl.bindings.count == 1,
            let binding = varDecl.bindings.first,
            isStoredBinding(binding)
        else {
            context.diagnose(Diagnostic(node: node, message: SwiduxDiagnostic.sliceMisused))
            return []
        }
        return []
    }
}
