// A macro expansion resolves names against the imports of the file it expands
// in, and `@Swidux` expands to an `@Observable` class. Re-exporting Observation
// makes `import Swidux` alone enough, as the getting-started snippets write it;
// without it that file gets "unknown attribute 'Observable'" reported against
// generated code. `Store` is itself built on Observation, so no client uses
// Swidux without it.
@_exported import Observation

/// Generates an `@Observable` peer observer class and ``SwiduxObservable``
/// conformance for a value-type state struct.
///
/// Apply `@Swidux` to a `nonisolated struct` that conforms to `Equatable` and
/// `Sendable`. The macro emits `<StructName>Observer` and bridges pack, unpack,
/// and undo restoration between the struct and its observer.
@attached(peer, names: suffixed(Observer))
@attached(
    extension,
    conformances: SwiduxObservable,
    names: named(Observer),
    named(init(observer:)),
    named(makeObserver(from:)),
    named(apply(_:to:)),
    named(applyRestore(from:to:)),
    named(init(swiduxRestoring:from:))
)
public macro Swidux() = #externalMacro(module: "SwiduxMacros", type: "SwiduxMacro")

/// Marks a stored `var` property whose type is itself a `@Swidux` struct so
/// the parent observer embeds a child observer class rather than copying the
/// slice as an opaque leaf.
@attached(peer)
public macro Slice() = #externalMacro(module: "SwiduxMacros", type: "SliceMacro")
