import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct SwiduxMacrosPlugin: CompilerPlugin {
    let providingMacros: [any Macro.Type] = [
        SwiduxMacro.self,
        SliceMacro.self,
    ]
}
