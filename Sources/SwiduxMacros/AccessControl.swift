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

/// The explicit setter access level (`private(set)`, `internal(set)`, etc.) if
/// present on `modifiers`.
func setterAccessLevel(of modifiers: DeclModifierListSyntax) -> AccessLevel? {
    for modifier in modifiers {
        guard let detail = modifier.detail, detail.detail.text == "set" else {
            continue
        }
        switch modifier.name.tokenKind {
        case .keyword(.private): return .private
        case .keyword(.fileprivate): return .fileprivate
        case .keyword(.internal): return .internal
        case .keyword(.package): return .package
        case .keyword(.public), .keyword(.open): return .public
        default: continue
        }
    }
    return nil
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

/// Preserves explicit setter access restrictions (`internal(set)`, `fileprivate(set)`,
/// `private(set)` -> `fileprivate(set)`, `package(set)`) on leaf observer
/// properties while keeping same-file `SwiduxObservable.apply(_:to:)` writable.
func setterAccessPrefix(
    structAccess: String?,
    member: AccessLevel?,
    setter: AccessLevel?
) -> String {
    guard let setter else { return "" }
    let structLevel = AccessLevel(keyword: structAccess) ?? .internal
    let effectiveMember = min(structLevel, member ?? .internal)
    let normalizedMember: AccessLevel = effectiveMember == .private ? .fileprivate : effectiveMember
    let effectiveSetter: AccessLevel = setter == .private ? .fileprivate : setter
    guard effectiveSetter < normalizedMember else { return "" }
    return "\(effectiveSetter.keyword)(set) "
}

/// The narrowest effective file-scope visibility imposed by enclosing containers
/// in `lexicalContext` (innermost first), or `nil` when no container restricts
/// visibility below `public`.
func enclosingContainerAccessCap(in lexicalContext: [Syntax]) -> AccessLevel? {
    let containers = lexicalContext.compactMap { $0.asProtocol(DeclGroupSyntax.self) }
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
        let declared = AccessLevel(container.modifiers) ?? .internal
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
        let containers = lexicalContext.compactMap { $0.asProtocol(DeclGroupSyntax.self) }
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

/// The generated memberwise initializer cannot be wider than its narrowest parameter property.
func initializerAccessPrefix(structAccess: String?, members: [AccessLevel?]) -> String {
    guard let narrowest = members.map({ $0 ?? .internal }).min() else {
        return structAccess.map { "\($0) " } ?? ""
    }
    return memberAccessPrefix(structAccess: structAccess, member: narrowest)
}
