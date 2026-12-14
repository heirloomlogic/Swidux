import SwiftSyntax

/// The access levels a struct or property can spell, narrowest first.
enum AccessLevel: Int, Comparable {
    case `private`
    case `fileprivate`
    case `internal`
    case `package`
    case `public`

    /// The level `modifiers` spell, ignoring setter-only forms such as
    /// `private(set)`, or `nil` when none is written.
    init?(_ modifiers: DeclModifierListSyntax) {
        for modifier in modifiers where modifier.detail == nil {
            switch modifier.name.tokenKind {
            case .keyword(.private): self = .private
            case .keyword(.fileprivate): self = .fileprivate
            case .keyword(.internal): self = .internal
            case .keyword(.package): self = .package
            case .keyword(.public), .keyword(.open): self = .public
            default: continue
            }
            return
        }
        return nil
    }

    /// The level a generator's struct-level access keyword names, if any.
    init?(keyword: String?) {
        switch keyword {
        case "private": self = .private
        case "fileprivate": self = .fileprivate
        case "internal": self = .internal
        case "package": self = .package
        case "public": self = .public
        default: return nil
        }
    }

    static func < (lhs: AccessLevel, rhs: AccessLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var keyword: String {
        switch self {
        case .private: "private"
        case .fileprivate: "fileprivate"
        case .internal: "internal"
        case .package: "package"
        case .public: "public"
        }
    }
}

/// The access prefix for a generated member mirroring a property: the struct's
/// own prefix, narrowed to the property's level when that is narrower.
///
/// Mirroring every member at the struct's level republished an internal member
/// of a `public` struct as a public, settable property of the generated class —
/// reachable from other modules through `store.observer` — and failed outright
/// when the member's type was itself internal. A `private` member becomes
/// `fileprivate`: the generated code that reads it lives in another type, in
/// the same file.
func memberAccessPrefix(structAccess: String?, member: AccessLevel?) -> String {
    let structPrefix = structAccess.map { "\($0) " } ?? ""
    // No modifier is implicitly `internal`, not "whatever the struct is".
    let member = member ?? .internal
    guard member < (AccessLevel(keyword: structAccess) ?? .internal) else { return structPrefix }
    switch member {
    case .private, .fileprivate: return "fileprivate "
    case .internal: return ""
    case .package, .public: return "\(member.keyword) "
    }
}

/// Generates `fileprivate(set)` for any leaf observer property whose effective
/// read visibility is wider than `fileprivate`, enforcing one-way read-only
/// observation outside the state declaration file while keeping same-file
/// `SwiduxObservable.apply(_:to:)` writable.
func leafSetterPrefix(structAccess: String?, member: AccessLevel?) -> String {
    let structLevel = AccessLevel(keyword: structAccess) ?? .internal
    let effectiveMember = min(structLevel, member ?? .internal)
    let normalizedMember: AccessLevel = effectiveMember == .private ? .fileprivate : effectiveMember
    return normalizedMember > .fileprivate ? "fileprivate(set) " : ""
}

/// The narrowest effective file-scope visibility imposed by enclosing containers
/// in `lexicalContext` (innermost first), or `nil` when no container restricts
/// visibility below `public`.
func enclosingContainerAccessCap(in lexicalContext: [Syntax]) -> AccessLevel? {
    let containers = lexicalContext.compactMap { $0.asProtocol((any DeclGroupSyntax).self) }
    guard !containers.isEmpty else { return nil }
    var cap: AccessLevel = .public
    for (index, container) in containers.enumerated() {
        let isOutermost = index == containers.count - 1
        if container.is(ExtensionDeclSyntax.self) {
            guard let explicit = AccessLevel(container.modifiers) else {
                // An unmarked `extension Outer` sets the default for unmarked
                // members to `internal`, not a ceiling on explicit `public` ones.
                continue
            }
            let effective: AccessLevel = (isOutermost && explicit == .private) ? .fileprivate : explicit
            cap = min(cap, effective)
            continue
        }
        let declared: AccessLevel
        if let explicit = AccessLevel(container.modifiers) {
            declared = explicit
        } else if index + 1 < containers.count,
            containers[index + 1].is(ExtensionDeclSyntax.self),
            let extAccess = AccessLevel(containers[index + 1].modifiers)
        {
            let isExtensionOutermost = index + 1 == containers.count - 1
            declared = (isExtensionOutermost && extAccess == .private) ? .fileprivate : extAccess
        } else {
            declared = .internal
        }
        let effective: AccessLevel = (isOutermost && declared == .private) ? .fileprivate : declared
        cap = min(cap, effective)
    }
    return cap
}

/// The access keyword for peer and conformance declarations generated for
/// `structDecl`, capped at the narrowest enclosing container's effective
/// file-scope visibility (`fileprivate` for top-level `private`/`fileprivate`
/// containers).
func peerAccessLevel(of structDecl: StructDeclSyntax, in lexicalContext: [Syntax]) -> String? {
    let declared = AccessLevel(structDecl.modifiers)
    let defaultFromExtension: AccessLevel? = {
        guard declared == nil,
            let ext = lexicalContext.first?.as(ExtensionDeclSyntax.self),
            let extAccess = AccessLevel(ext.modifiers)
        else { return nil }
        let containers = lexicalContext.compactMap { $0.asProtocol((any DeclGroupSyntax).self) }
        let isOutermost = containers.count == 1
        return (isOutermost && extAccess == .private) ? .fileprivate : extAccess
    }()
    let structEffective: AccessLevel =
        switch declared {
        case .private: .fileprivate
        case nil: defaultFromExtension ?? .internal
        case let level?: level
        }
    let containerCap = enclosingContainerAccessCap(in: lexicalContext) ?? .public
    let resolved = min(structEffective, containerCap)
    switch resolved {
    case .private, .fileprivate:
        return "fileprivate"
    case .internal:
        return declared == .internal && containerCap >= .internal ? "internal" : nil
    case .package:
        return "package"
    case .public:
        return "public"
    }
}

func hasUsableFromInlineAttribute(_ attributes: AttributeListSyntax) -> Bool {
    attributes.contains { element in
        guard case .attribute(let attr) = element,
            let identifier = attr.attributeName.as(IdentifierTypeSyntax.self)
        else { return false }
        return identifier.name.text == "usableFromInline"
    }
}

/// Whether the peer observer class and `SwiduxObservable` conformance members
/// for `structDecl` must carry `@usableFromInline` so `@inlinable` functions
/// referencing `structDecl` across module boundaries can link.
func requiresUsableFromInline(
    of structDecl: StructDeclSyntax,
    in lexicalContext: [Syntax],
    resolvedAccessLevel: String?
) -> Bool {
    let resolved = AccessLevel(keyword: resolvedAccessLevel) ?? .internal
    guard resolved == .internal || resolved == .package else { return false }

    let structDeclared = AccessLevel(structDecl.modifiers)
    let structHasUFI = hasUsableFromInlineAttribute(structDecl.attributes)
    guard structDeclared == .public || structHasUFI else { return false }

    var sawUsableFromInline = structHasUFI
    let containers = lexicalContext.compactMap { $0.asProtocol((any DeclGroupSyntax).self) }
    for (index, container) in containers.enumerated() {
        if container.is(ExtensionDeclSyntax.self) {
            continue
        }
        let containerDeclared: AccessLevel?
        if let explicit = AccessLevel(container.modifiers) {
            containerDeclared = explicit
        } else if index + 1 < containers.count,
            containers[index + 1].is(ExtensionDeclSyntax.self),
            let extAccess = AccessLevel(containers[index + 1].modifiers)
        {
            let isExtensionOutermost = index + 1 == containers.count - 1
            containerDeclared = (isExtensionOutermost && extAccess == .private) ? .fileprivate : extAccess
        } else {
            containerDeclared = nil
        }
        let containerHasUFI = hasUsableFromInlineAttribute(container.attributes)
        guard containerDeclared == .public || containerHasUFI else { return false }
        sawUsableFromInline = sawUsableFromInline || containerHasUFI
    }
    return sawUsableFromInline
}

/// Whether the observer class property for `property` must carry
/// `@usableFromInline`.
func propertyRequiresUsableFromInline(
    _ property: ClassifiedProperty,
    structAccess: String?,
    structIsUsableFromInline: Bool
) -> Bool {
    let structLevel = AccessLevel(keyword: structAccess) ?? .internal
    let effective = min(structLevel, property.accessLevel ?? .internal)
    guard effective == .internal || effective == .package else { return false }
    return property.isUsableFromInline || (structIsUsableFromInline && property.accessLevel == .public)
}
