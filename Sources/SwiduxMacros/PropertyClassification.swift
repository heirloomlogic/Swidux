import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

/// Diagnoses stored properties the classifier would silently skip — a missing
/// type annotation, a combined (multi-binding) or tuple-pattern declaration, or
/// a declaration inside `#if` — and `lazy` ones the generated code can't read.
/// A skipped property never reaches the generated observer, so its value
/// resets on every pack with no other signal; make it a compile error.
///
/// Unconditional `let` properties aren't mirrored (an immutable leaf can't lose
/// state, and a `let` without a default is diagnosed separately by
/// `SwiduxMacro`), whereas stored `let` bindings inside `#if` are still flagged
/// because they affect synthesized initializers across build configurations.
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
            isStoredInstanceProperty(varDecl, includingLets: false),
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
    }
}

/// Flags every stored property declared under `#if`, at any depth.
///
/// The classifier sees only the struct's direct members, and emitting the
/// property unconditionally would reference it in configurations where it
/// doesn't exist. Re-emitting matching `#if` blocks in the observer and
/// initializers is possible, but a pointed error is the smaller, safer fix.
///
/// Only members the macro would carry or must initialize are flagged; computed
/// and type-level ones never reach generated code.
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
private func isStoredInstanceProperty(_ varDecl: VariableDeclSyntax, includingLets: Bool) -> Bool {
    let keyword = varDecl.bindingSpecifier.tokenKind
    guard keyword == .keyword(.var) || (includingLets && keyword == .keyword(.let)),
        !isTypeMember(varDecl),
        let first = varDecl.bindings.first
    else { return false }
    return isStoredBinding(first)
}

/// The names of the struct's instance `let` properties that have no default.
///
/// `@Swidux` doesn't mirror `let`s, but every initializer it generates must
/// still initialize them. The restoring initializer keeps `current`'s value;
/// `init(observer:)` has no value to give them, so `@Swidux` diagnoses them
/// (`letRequiresDefault`). A `let` with a default is already initialized and
/// must not be assigned again.
func undefaultedLetNames(of structDecl: StructDeclSyntax) -> [String] {
    structDecl.memberBlock.members.flatMap { member -> [String] in
        guard let varDecl = member.decl.as(VariableDeclSyntax.self),
            varDecl.bindingSpecifier.tokenKind == .keyword(.let),
            !isTypeMember(varDecl)
        else { return [] }
        return varDecl.bindings.compactMap { binding in
            guard binding.initializer == nil else { return nil }
            return binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text
        }
    }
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

/// Returns the trailing marker name of `attribute`, supporting both unqualified
/// (`@Slice`) and module-qualified (`@Swidux.Slice`) spellings.
func attributeMarkerName(_ attribute: AttributeSyntax) -> String? {
    if let identifier = attribute.attributeName.as(IdentifierTypeSyntax.self) {
        return unquotedIdentifier(identifier.name.text)
    }
    if let member = attribute.attributeName.as(MemberTypeSyntax.self) {
        return unquotedIdentifier(member.name.text)
    }
    return nil
}

/// Whether a declaration is `lazy`. The classifier skips it, so the generated
/// code — which reads each property from an immutable value — never names it;
/// `diagnoseSkippedStoredProperties` reports it instead.
func isLazy(_ varDecl: VariableDeclSyntax) -> Bool {
    varDecl.modifiers.contains { $0.name.tokenKind == .keyword(.lazy) }
}

/// Whether a declaration is type-level (`static`/`class`) rather than instance
/// state. `@Swidux` does not mirror it: the generated code reads every property
/// through an instance, and a static one isn't reachable that way.
func isTypeMember(_ varDecl: VariableDeclSyntax) -> Bool {
    varDecl.modifiers.contains { modifier in
        modifier.name.tokenKind == .keyword(.static) || modifier.name.tokenKind == .keyword(.class)
    }
}

/// Whether a binding stores its value: it has no accessor block, or one made up
/// only of `willSet`/`didSet` observers.
///
/// An observer doesn't make a property computed — it still has storage, so it
/// is state the macro must carry. A getter, explicit or shorthand, does.
/// The generated observer class doesn't need the observers: it only holds the
/// value, and packing assigns inside an `init`, where observers don't fire.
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
    let kind: PropertyKind
    let defaultValue: ExprSyntax?
    let binding: PatternBindingSyntax
    /// Whether the property carries `@Slice`. Differs from `kind == .nested`
    /// only for a type `@Slice` can't nest, which is diagnosed and kept a leaf.
    let isMarkedSlice: Bool
    /// The access level the property spells, if any; the generated observer
    /// never republishes it wider. See `memberAccessPrefix`.
    let accessLevel: AccessLevel?

    var observerTypeName: String {
        switch kind {
        case .nested:
            return suffixedTypeName(baseTypeName, suffix: "Observer")
        case .leaf:
            return typeSyntax.trimmedDescription
        }
    }

    var baseTypeName: String {
        if let identifier = typeSyntax.as(IdentifierTypeSyntax.self) {
            return identifier.name.text
        }
        return typeSyntax.trimmedDescription
    }
}

func classifyProperties(of structDecl: StructDeclSyntax) -> [ClassifiedProperty] {
    structDecl.memberBlock.members.compactMap { member -> ClassifiedProperty? in
        guard let varDecl = member.decl.as(VariableDeclSyntax.self),
            varDecl.bindingSpecifier.tokenKind == .keyword(.var),
            !isTypeMember(varDecl),
            !isLazy(varDecl),
            let binding = varDecl.bindings.first,
            isStoredBinding(binding),
            let pattern = binding.pattern.as(IdentifierPatternSyntax.self),
            let typeAnnotation = binding.typeAnnotation
        else { return nil }

        let name = pattern.identifier.text
        let typeSyntax = typeAnnotation.type
        let defaultValue = binding.initializer?.value

        let hasNested = varDecl.attributes.contains { attr in
            guard case .attribute(let attrSyntax) = attr else { return false }
            return attributeMarkerName(attrSyntax) == "Slice"
        }

        return ClassifiedProperty(
            name: name,
            typeSyntax: typeSyntax,
            kind: hasNested && isDirectlyNamedType(typeSyntax) ? .nested : .leaf,
            defaultValue: defaultValue,
            binding: binding,
            isMarkedSlice: hasNested,
            accessLevel: AccessLevel(varDecl.modifiers)
        )
    }
}

/// Diagnostics for struct shapes `@Swidux` can't generate peers for: generic
/// parameters, which a separate peer declaration can't name, and `private`/
/// `fileprivate` access when nested, where the peers must name the struct from
/// outside it.
///
/// A `private`/`fileprivate` struct at file scope (`lexicalContext.isEmpty`) is
/// exempted, since both mean "this file" and the peers can simply be emitted
/// `fileprivate` beside it. A nested `private` type — or a struct inside a
/// `private` inner container — is narrower than anything an extension at file
/// scope can name.
///
/// Empty when the struct is supported. Callers emit no expansion otherwise, so
/// the error stands alone instead of arriving with a wall of failures reported
/// against generated code.
func unsupportedStructDiagnostics(
    of structDecl: StructDeclSyntax,
    lexicalContext: [Syntax] = []
) -> [Diagnostic] {
    var diagnostics: [Diagnostic] = []
    if let generics = structDecl.genericParameterClause {
        diagnostics.append(Diagnostic(node: generics, message: SwiduxDiagnostic.genericStruct))
    }
    if !lexicalContext.isEmpty,
        let modifier = structDecl.modifiers.first(where: {
            $0.name.tokenKind == .keyword(.private) || $0.name.tokenKind == .keyword(.fileprivate)
        })
    {
        diagnostics.append(
            Diagnostic(node: modifier, message: SwiduxDiagnostic.restrictedAccessStruct))
    }
    let containers = lexicalContext.compactMap { $0.asProtocol(DeclGroupSyntax.self) }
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
/// appending `Observer` names its observer class. An optional, collection or
/// generic spelling has no such name.
func isDirectlyNamedType(_ type: TypeSyntax) -> Bool {
    if let identifier = type.as(IdentifierTypeSyntax.self) {
        return identifier.genericArgumentClause == nil
    }
    if let member = type.as(MemberTypeSyntax.self) {
        return member.genericArgumentClause == nil && isDirectlyNamedType(member.baseType)
    }
    return false
}
