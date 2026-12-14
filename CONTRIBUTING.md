# Contributing to Swidux

## Enable dev tooling before your first build

Swidux is a published package, so its dev-only tooling — the
[Persnicket](https://github.com/HeirloomLogic/Persnicket) `swift-format` linter
(Persnoop) and the DocC command plugin — is **gated behind a gitignored
`.dev-tooling` sentinel** in `Package.swift`. This keeps Persnicket and
swift-docc-plugin out of downstream consumers' dependency graphs: a plain
checkout resolves only `swift-syntax`.

Maintainers opt in by creating the sentinel **once, before the first build**:

```sh
touch .dev-tooling
```

With the sentinel present, `swift build` resolves Persnicket and runs
`swift-format` lint as a pre-build step across every target — identically on the
command line and in Xcode (CI omits `.dev-tooling` in `test.yml`, creates
`.dev-tooling` in `.github/workflows/lint.yml` to resolve Persnicket's
`ci-lint-setup` problem matcher before running standalone
`xcrun swift-format lint --strict`, and creates `.dev-tooling` in
`.github/workflows/documentation.yml` to run the DocC plugin).
Without it, your build mirrors a consumer's: no Persnicket, no linting, no DocC
plugin.

## If you built *before* creating the sentinel

SwiftPM caches the evaluated manifest keyed on `Package.swift`'s **text**. The
sentinel is an external file, so the manifest text is byte-identical whether or
not it exists — once SwiftPM has cached a consumer-mode evaluation, creating
`.dev-tooling` changes nothing until you clear that cache layer:

```sh
swift package purge-cache
swift package resolve
```

Note: `swift package reset` and Xcode's **Reset Package Caches** do **not** clear
this layer. `purge-cache` is the specific verb. (In Xcode: quit Xcode, run
`swift package purge-cache`, reopen `Package.swift`, then **File → Packages →
Resolve Package Versions** if stale dependencies linger.)

A fresh clone that runs `touch .dev-tooling` before its very first build avoids
all of this — the first and only manifest evaluation already sees the sentinel.

## Linting

CI runs `swift-format lint --strict` and fails on violations, so run the linter locally before opening a PR. With the sentinel in place, Persnoop lints SwiftPM target sources (`Sources/` and `Tests/`) on every `swift build` — but that in-build pass is **not** the same check: Persnoop runs without `--strict` (so findings emit warnings without failing `swift build`) and does not lint `Package.swift` or `Examples/Counter/`, whereas CI runs `--strict` across the full path list and turns every finding into an error. Run the exact CI command before pushing:

```sh
xcrun swift-format lint --strict --parallel --recursive --configuration .swift-format Package.swift Sources Tests Examples/Counter
```

To reformat in place, use the Persnipe command plugin:

```sh
swift package plugin --allow-writing-to-package-directory format-source-code
```

## Full verification checklist

Before merging changes to Swidux itself, verify all seven checks pass locally (and confirm the full 5-destination `xcodebuild` matrix used in CI when touching platform UI or build settings):

```sh
swift test
swift test -c release
xcrun swift-format lint --strict --parallel --recursive --configuration .swift-format Package.swift Sources Tests Examples/Counter
xcodebuild build -scheme Swidux-Package -destination 'generic/platform=iOS Simulator' -skipMacroValidation -skipPackagePluginValidation
xcodebuild build-for-testing -project Examples/Counter/Counter.xcodeproj -scheme Counter -destination 'platform=macOS' -skipMacroValidation -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO
xcodebuild build -project Examples/Counter/Counter.xcodeproj -scheme Counter -destination 'generic/platform=iOS Simulator' -skipMacroValidation -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO
swift package --allow-writing-to-directory /tmp/swidux-docs \
  generate-documentation \
  --target Swidux --target SwiduxAnalytics --target SwiduxFeatureFlags \
  --target SwiduxKillswitch --target SwiduxParentalGate --target SwiduxPaywall \
  --target SwiduxStoreKitPaywall --target SwiduxDevPaywallUI \
  --enable-experimental-combined-documentation --disable-indexing \
  --transform-for-static-hosting --hosting-base-path /Swidux \
  --warnings-as-errors \
  --output-path /tmp/swidux-docs
```

If `.dev-tooling` is enabled while running local `Examples/Counter` `xcodebuild` commands, revert any dev-plugin pin additions afterward with `git checkout -- Examples/Counter/Counter.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

## Release notes

Write release notes on the GitHub Release. Releases are the only record of changes; `CHANGELOG.md` just points there.

Swidux follows semantic versioning. A source-breaking change — a removed or renamed public symbol, a new requirement on a public protocol, a new case in a public enum that apps switch over, a behavior change that existing code must adapt to — ships only in a major version (currently 3.x).

Label your PR `breaking`, `enhancement`, `changed`, `bug`, `security`, or `documentation`. `.github/release.yml` groups the auto-generated notes under those headings; unlabeled PRs land in **Other Changes** rather than being dropped. A breaking PR can carry a topic label too and is still listed under **Breaking**. Each breaking change also needs a hand-written migration note in the release.
