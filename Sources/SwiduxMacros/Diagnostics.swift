import SwiftDiagnostics

enum SwiduxDiagnostic: DiagnosticMessage {
    case requiresStruct
    case requiresTypeAnnotation
    case singleBindingPerDeclaration
    case unqualifiedNestedType(name: String, enclosing: String)
    case storedPropertyInIfConfig
    case requiresIdentifierPattern
    case lazyStoredProperty
    case genericStruct
    case restrictedAccessStruct
    case restrictedAccessContainer
    case sliceRequiresNamedType
    case slicePropertyShadowsType(name: String)
    case selfInDefaultValue(enclosing: String)
    case letRequiresDefault

    var severity: DiagnosticSeverity { .error }

    var message: String {
        switch self {
        case .requiresStruct:
            return "@Swidux can only be applied to structs"
        case .requiresTypeAnnotation:
            return
                "Stored properties need an explicit type annotation (var name: Type = …); a property with an inferred type is invisible to the macro, so its value would silently reset instead of being observed"
        case .singleBindingPerDeclaration:
            return
                "Declare each stored property separately (var a: Int; var b: Int); only the first binding of a combined declaration is visible to the macro, so the rest would silently reset instead of being observed"
        case .unqualifiedNestedType(let name, let enclosing):
            return
                "Nested type '\(name)' must be written with its qualified name '\(enclosing).\(name)'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve"
        case .storedPropertyInIfConfig:
            return
                "Stored properties inside #if are not supported; they are invisible to the macro, so their values would silently reset instead of being observed. Declare the property unconditionally and move the #if into its type or value"
        case .requiresIdentifierPattern:
            return
                "Declare each stored property with a plain name (var a: Int); a tuple-pattern property is invisible to the macro, so its values would silently reset instead of being observed"
        case .lazyStoredProperty:
            return
                "lazy stored properties are not supported; the generated code reads every stored property from an immutable value, which can't run a lazy initializer. Store the value eagerly or make it computed"
        case .genericStruct:
            return
                "@Swidux can't be applied to a generic struct; the generated peer is a separate declaration that can't name the struct's generic parameters. Hand-write the SwiduxObservable conformance instead"
        case .restrictedAccessStruct:
            return
                "@Swidux can't be applied to a private or fileprivate struct; the generated peer declarations must name its type from outside it. Make the struct internal or wider"
        case .restrictedAccessContainer:
            return
                "@Swidux can't be applied inside a private nested type; the generated extension must name it from file scope. Make the enclosing type fileprivate or wider"
        case .sliceRequiresNamedType:
            return
                "@Slice requires the property's type to name a @Swidux struct directly (UIState or Feature.UIState), not an optional, collection, or generic type"
        case .slicePropertyShadowsType(let name):
            return
                "@Slice property '\(name)' cannot share the same name as its type '\(name)'; the generated init(observer:) refers to the type by name. Rename the property"
        case .selfInDefaultValue(let enclosing):
            return
                "'Self' in a property's type or default value must be written as '\(enclosing)'; the generated observer class is emitted outside the struct, where Self doesn't refer to it"
        case .letRequiresDefault:
            return
                "A let without a default can't be rebuilt by the generated init(observer:), which reads only the var properties the observer mirrors; give it a default, or make it a var"
        }
    }

    /// Stable per-case identifier. Spelled out rather than derived from a raw
    /// value so the cases with associated values can carry what their messages need.
    private var id: String {
        switch self {
        case .requiresStruct: return "requiresStruct"
        case .requiresTypeAnnotation: return "requiresTypeAnnotation"
        case .singleBindingPerDeclaration: return "singleBindingPerDeclaration"
        case .unqualifiedNestedType: return "unqualifiedNestedType"
        case .storedPropertyInIfConfig: return "storedPropertyInIfConfig"
        case .requiresIdentifierPattern: return "requiresIdentifierPattern"
        case .lazyStoredProperty: return "lazyStoredProperty"
        case .genericStruct: return "genericStruct"
        case .restrictedAccessStruct: return "restrictedAccessStruct"
        case .restrictedAccessContainer: return "restrictedAccessContainer"
        case .sliceRequiresNamedType: return "sliceRequiresNamedType"
        case .slicePropertyShadowsType: return "slicePropertyShadowsType"
        case .selfInDefaultValue: return "selfInDefaultValue"
        case .letRequiresDefault: return "letRequiresDefault"
        }
    }

    var diagnosticID: MessageID {
        MessageID(domain: "SwiduxMacros", id: id)
    }
}
