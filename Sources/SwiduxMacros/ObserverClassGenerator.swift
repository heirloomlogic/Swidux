import SwiftSyntax
import SwiftSyntaxBuilder

func generateObserverClass(
    structName: String,
    properties: [ClassifiedProperty],
    accessLevel: String?,
    useExplicitClassAccess: Bool = true,
    isUsableFromInline: Bool = false,
    availability: [String] = []
) -> DeclSyntax {
    let className = "\(unquotedIdentifier(structName))Observer"
    let accessPrefix = accessLevel.map { "\($0) " } ?? ""
    let effectiveClassPrefix = useExplicitClassAccess ? accessPrefix : ""
    let ufiLine = isUsableFromInline ? "@usableFromInline\n" : ""

    var usedNames: Set<String> = []
    for prop in properties {
        let identifier = unquotedIdentifier(prop.name)
        usedNames.insert(identifier)
        usedNames.insert("_\(identifier)")
    }
    var backingNames: [Int: String] = [:]
    for (index, prop) in properties.enumerated()
    where prop.kind == .leaf
        && (isBacktickedIdentifier(prop.name)
            || propertyRequiresUsableFromInline(
                prop,
                structAccess: accessLevel,
                structIsUsableFromInline: isUsableFromInline
            ))
    {
        var candidate = "_swiduxBacking\(index)"
        while usedNames.contains(candidate) {
            candidate += "_"
        }
        usedNames.insert(candidate)
        backingNames[index] = candidate
    }

    let memberLines = properties.enumerated().map { index, prop -> String in
        let isImmutable = prop.kind == .nested
        let binding = isImmutable ? "let" : "var"
        let access = memberAccessPrefix(structAccess: accessLevel, member: prop.accessLevel)
        let setter = isImmutable ? "" : leafSetterPrefix(structAccess: accessLevel, member: prop.accessLevel)
        let propNeedsUFI = propertyRequiresUsableFromInline(
            prop,
            structAccess: accessLevel,
            structIsUsableFromInline: isUsableFromInline
        )
        let propUfiLine = propNeedsUFI ? "@usableFromInline\n    " : ""
        if let backingName = backingNames[index] {
            return """
                    @ObservationIgnored
                    private var \(backingName): \(prop.observerTypeName)

                    \(propUfiLine)\(access)\(setter)var \(prop.name): \(prop.observerTypeName) {
                        get {
                            access(keyPath: \\.\(prop.name))
                            return \(backingName)
                        }
                        set {
                            guard _SwiduxRestore.shouldNotifyObservers(\(backingName), newValue) else {
                                \(backingName) = newValue
                                return
                            }
                            withMutation(keyPath: \\.\(prop.name)) {
                                \(backingName) = newValue
                            }
                        }
                    }
                """
        }
        let plainUfiLine = propNeedsUFI ? "    @usableFromInline\n" : ""
        return "\(plainUfiLine)    \(access)\(setter)\(binding) \(prop.name): \(prop.observerTypeName)"
    }.joined(separator: "\n")

    let memberwiseParams = properties.enumerated().map { index, prop -> String in
        switch prop.kind {
        case .nested:
            return "_ _swiduxValue\(index): \(prop.observerTypeName)"
        case .leaf:
            let paramType = leafAutoclosureReturnType(for: prop)
            return "_ _swiduxValue\(index): @autoclosure () -> \(paramType)"
        }
    }.joined(separator: ", ")

    let initAssignments = properties.enumerated().map { index, prop in
        switch prop.kind {
        case .nested:
            return "        self.\(prop.name) = _swiduxValue\(index)"
        case .leaf:
            let target = backingNames[index] ?? prop.name
            return "        self.\(target) = _swiduxValue\(index)()"
        }
    }.joined(separator: "\n")

    let initializer: String =
        properties.isEmpty
        ? "    fileprivate init() {}"
        : """
            fileprivate init(\(memberwiseParams)) {
        \(initAssignments)
            }
        """

    let availabilityBlock = availability.isEmpty ? "" : availability.joined(separator: "\n") + "\n"
    let body = [memberLines, initializer].filter { !$0.isEmpty }.joined(separator: "\n\n")
    let source = """
        \(availabilityBlock)@Observable
        @MainActor
        \(ufiLine)\(effectiveClassPrefix)final class \(className): Sendable {
        \(body)
        }
        """

    return DeclSyntax(stringLiteral: source)
}

func isBacktickedIdentifier(_ name: String) -> Bool {
    name.hasPrefix("`") && name.hasSuffix("`") && name.count >= 2
}

private func leafAutoclosureReturnType(for property: ClassifiedProperty) -> String {
    if let iuo = property.observerTypeSyntax.as(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
        return "\(iuo.wrappedType.trimmedDescription)?"
    }
    return property.observerTypeName
}
