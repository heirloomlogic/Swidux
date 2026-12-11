import SwiftSyntax
import SwiftSyntaxBuilder

/// Generates the `SwiduxObservable` conformance extension for a `@Swidux` struct.
func generateConformanceExtension(
    typeName: String,
    properties: [ClassifiedProperty],
    keptLets: [String] = [],
    accessLevel: String?,
    availability: [String] = []
) -> ExtensionDeclSyntax? {
    let observerName = suffixedTypeName(typeName, suffix: "Observer")
    let accessPrefix = accessLevel.map { "\($0) " } ?? ""

    let initLines = properties.map { prop -> String in
        switch prop.kind {
        case .nested:
            return "        self.\(prop.name) = \(prop.baseTypeName)(observer: observer.\(prop.name))"
        case .leaf:
            return "        self.\(prop.name) = observer.\(prop.name)"
        }
    }.joined(separator: "\n")

    let makeArgs = properties.map { prop -> String in
        let label = unquotedIdentifier(prop.name)
        switch prop.kind {
        case .nested:
            return "            \(label): \(prop.baseTypeName).makeObserver(from: state.\(prop.name))"
        case .leaf:
            return "            \(label): state.\(prop.name)"
        }
    }.joined(separator: ",\n")

    let applyLines = properties.map { prop -> String in
        switch prop.kind {
        case .nested:
            return "        \(prop.baseTypeName).apply(snapshot.\(prop.name), to: observer.\(prop.name))"
        case .leaf:
            return "        observer.\(prop.name) = snapshot.\(prop.name)"
        }
    }.joined(separator: "\n")

    let restoreLines =
        (properties.map { prop -> String in
            "        self.\(prop.name) = SwiduxRestore.restored(current.\(prop.name), from: snapshot.\(prop.name))"
        } + keptLets.map { "        self.\($0) = current.\($0)" }).joined(separator: "\n")

    let availabilityBlock = availability.isEmpty ? "" : availability.joined(separator: "\n") + "\n"
    let source = """
        \(availabilityBlock)extension \(typeName): SwiduxObservable {
            \(accessPrefix)typealias Observer = \(observerName)

            @MainActor
            \(accessPrefix)init(observer: \(observerName)) {
        \(initLines)
            }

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

            @MainActor
            \(accessPrefix)static func applyRestore(from snapshot: Self, to current: inout Self) {
                guard Self.restoresOnUndo else { return }
                current = Self(swiduxRestoring: current, from: snapshot)
            }

            @MainActor
            private init(swiduxRestoring current: Self, from snapshot: Self) {
        \(restoreLines)
            }
        }
        """

    return DeclSyntax(stringLiteral: source).as(ExtensionDeclSyntax.self)
}
