import SwiftDiagnostics

enum SwiduxDiagnostic: DiagnosticMessage {
    case requiresStruct
    case requiresTypeAnnotation
    case singleBindingPerDeclaration
    case privateNestedType(name: String, enclosing: String)
    case storedPropertyInIfConfig
    case requiresIdentifierPattern
    case lazyStoredProperty
    case genericStruct
    case enclosingGenericContainer
    case localScopeStruct
    case mainActorIsolatedStruct
    case restrictedAccessStruct
    case restrictedAccessContainer
    case sliceRequiresNamedType
    case sliceMisused
    case slicePropertyShadowsType(name: String)
    case propertyShadowsSliceType(propertyName: String, typeName: String)
    case observationStorageCollision(name: String)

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
        case .privateNestedType(let name, let enclosing):
            return
                "Nested type '\(name)' is private and inaccessible from the generated '\(enclosing)Observer' peer in the same file; widen '\(name)' to fileprivate or internal"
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
        case .enclosingGenericContainer:
            return
                "@Swidux can't be applied inside a generic container; the generated extension can't name the enclosing type's generic parameters. Hand-write the SwiduxObservable conformance instead"
        case .localScopeStruct:
            return
                "@Swidux can only be applied to types declared at file scope or nested inside another type, not inside a function or closure"
        case .mainActorIsolatedStruct:
            return
                "@Swidux state structs cannot be marked @MainActor; mark the struct 'nonisolated' so it can cross the MainActor boundary in Store"
        case .restrictedAccessStruct:
            return
                "@Swidux can't be applied to a nested private struct; the generated peer declarations must name its type from outside it. Make the struct fileprivate or wider"
        case .restrictedAccessContainer:
            return
                "@Swidux can't be applied inside a private nested type; the generated extension must name it from file scope. Make the enclosing type fileprivate or wider"
        case .sliceRequiresNamedType:
            return
                "@Slice requires the property's type to name a @Swidux struct directly (UIState or Feature.UIState), not an optional, collection, or generic type"
        case .sliceMisused:
            return "@Slice can only be applied to a stored instance 'var' property"
        case .slicePropertyShadowsType(let name):
            return
                "@Slice property '\(name)' cannot share the same name as its type '\(name)'; the generated methods refer to the type by name. Rename the property"
        case .propertyShadowsSliceType(let propertyName, let typeName):
            return
                "Property '\(propertyName)' shadows '\(typeName)' inside generated observer methods; rename '\(propertyName)'"
        case .observationStorageCollision(let name):
            return
                "Property '\(name)' collides with storage synthesized by @Observable on the generated observer class; rename '\(name)'"
        }
    }

    /// Stable per-case identifier. Spelled out rather than derived from a raw
    /// value so the cases with associated values can carry what their messages need.
    private var id: String {
        switch self {
        case .requiresStruct: return "requiresStruct"
        case .requiresTypeAnnotation: return "requiresTypeAnnotation"
        case .singleBindingPerDeclaration: return "singleBindingPerDeclaration"
        case .privateNestedType: return "privateNestedType"
        case .storedPropertyInIfConfig: return "storedPropertyInIfConfig"
        case .requiresIdentifierPattern: return "requiresIdentifierPattern"
        case .lazyStoredProperty: return "lazyStoredProperty"
        case .genericStruct: return "genericStruct"
        case .enclosingGenericContainer: return "enclosingGenericContainer"
        case .localScopeStruct: return "localScopeStruct"
        case .mainActorIsolatedStruct: return "mainActorIsolatedStruct"
        case .restrictedAccessStruct: return "restrictedAccessStruct"
        case .restrictedAccessContainer: return "restrictedAccessContainer"
        case .sliceRequiresNamedType: return "sliceRequiresNamedType"
        case .sliceMisused: return "sliceMisused"
        case .slicePropertyShadowsType: return "slicePropertyShadowsType"
        case .propertyShadowsSliceType: return "propertyShadowsSliceType"
        case .observationStorageCollision: return "observationStorageCollision"
        }
    }

    var diagnosticID: MessageID {
        MessageID(domain: "SwiduxMacros", id: id)
    }
}

struct SwiduxFixItMessage: FixItMessage {
    let message: String
    let fixItID: MessageID

    init(_ message: String, id: String) {
        self.message = message
        self.fixItID = MessageID(domain: "SwiduxMacros", id: id)
    }
}
