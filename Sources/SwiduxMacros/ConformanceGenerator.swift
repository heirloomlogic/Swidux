import SwiftSyntax
import SwiftSyntaxBuilder

/// Generates the `SwiduxObservable` conformance extension for a `@Swidux` struct.
func generateConformanceExtension(
    typeName: String,
    properties: [ClassifiedProperty],
    accessLevel: String?,
    availability: [String] = []
) -> ExtensionDeclSyntax? {
    let observerName = suffixedTypeName(typeName, suffix: "Observer")
    let accessPrefix = accessLevel.map { "\($0) " } ?? ""

    let makeArgs = properties.map { prop -> String in
        let label = unquotedIdentifier(prop.name)
        switch prop.kind {
        case .nested:
            return "            \(label): Swift.type(of: state.\(prop.name)).makeObserver(from: state.\(prop.name))"
        case .leaf:
            return "            \(label): state.\(prop.name)"
        }
    }.joined(separator: ",\n")

    let applyLines = properties.compactMap { prop -> String? in
        switch prop.kind {
        case .nested:
            return
                "        Swift.type(of: snapshot.\(prop.name)).apply(snapshot.\(prop.name), to: observer.\(prop.name))"
        case .leaf:
            return "        observer.\(prop.name) = snapshot.\(prop.name)"
        }
    }.joined(separator: "\n")

    let restoreLines = properties.compactMap { prop -> String? in
        if prop.isConstant, prop.defaultValue != nil {
            return nil
        }
        let call = "_SwiduxRestore.restored(current.\(prop.name), from: snapshot.\(prop.name))"
        return "        self.\(prop.name) = \(call)"
    }.joined(separator: "\n")

    let availabilityBlock = availability.isEmpty ? "" : availability.joined(separator: "\n") + "\n"
    let source = """
        \(availabilityBlock)extension \(typeName): SwiduxObservable {
            \(accessPrefix)typealias Observer = \(observerName)

            @MainActor
            \(accessPrefix)static func makeObserver(from state: Self) -> \(observerName) {
                \(observerName)(
        \(makeArgs)
                )
            }

            @MainActor
            \(accessPrefix)static func apply(_ snapshot: Self, to observer: \(observerName)) {
        \(applyLines)
            }

            \(accessPrefix)static func applyRestore(from snapshot: Self, to current: inout Self) {
                guard Self.restoresOnUndo else { return }
                current = Self(swiduxRestoring: current, from: snapshot)
            }

            private init(swiduxRestoring current: Self, from snapshot: Self) {
        \(restoreLines)
            }
        }
        """

    return DeclSyntax(stringLiteral: source).as(ExtensionDeclSyntax.self)
}
