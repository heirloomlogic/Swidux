# Security Posture

What Swidux's soft controls actually guarantee, and what to do when you need a hard one.

## Overview

Several Swidux behaviors look like security controls but are deliberately not. The killswitch fails open. The parental gate is client-side arithmetic. The paywall gate is a boolean in app state. Each of those is the right default for the kind of app Swidux targets — but only if you know which is which.

This article states each by-design limit in one place: the behavior, why it is that way, and what to do instead if your threat model needs a harder guarantee. Nothing here is a bug report. Everything here is a decision, and every one of them is reversible on your side of the API.

The short version: **Swidux's remote-control and gating features are product controls, not security boundaries.** They shape what a cooperative user experiences. They do not withstand a user who controls the device — nothing client-side does. Anything you genuinely need to protect belongs behind a server you control.

## 1. The killswitch fails open

`KillswitchVerdict.evaluate` returns `.allowed` when it cannot decide, along three separate paths:

- An unparseable local version string returns `.allowed` and logs an error — the killswitch is silently inert for that install.
- No matching rule in the config falls through to `.allowed`.
- A fetch failure with no cache dispatches only `.fetchFailed`, which sets `state.lastFetchError` and leaves `state.verdict` untouched. `verdict` defaults to `.unknown`, and `.unknown` is not blocked.

So a device kept offline never blocks, and a device that has never once fetched a config never blocks.

**Why.** The alternative — fail closed — means a CDN outage, a DNS failure, or a bad deploy bricks every copy of your app simultaneously, including for users who are doing nothing wrong. That is a far larger and far more likely harm than an out-of-date client continuing to run. A killswitch that can take down your whole install base on a network blip is a bigger risk than the thing it protects against.

**What it is for.** Retiring versions with a broken API contract, forcing an upgrade past a data-corrupting bug, sunsetting a backend. It is an *update nudge with teeth*, and it works because the overwhelming majority of users are not adversaries.

**If you need a hard guarantee.** Enforce it server-side. Have the backend reject requests from client versions you have retired, and let the killswitch handle the UI. The client-side blocker then becomes a courtesy — it explains the failure instead of causing it. That way an offline client gets no data, which is the actual enforcement, and a cooperative client gets a clear message.

## 2. The parental gate is an intent gate

`ParentalGatePlugin` compares the submitted answer to `challenge.expected`, which lives in client state. The arithmetic challenge is small by design. Validation, attempt counting, and granting the reason happen synchronously during `.submitAnswer`; acceptance and rejection actions are notifications and cannot grant access on their own.

Reaching the attempt limit starts a cooldown that refuses all answers until its deadline, hiding the math challenge and disabling both submission and challenge regeneration while active. Dismissing or reopening the gate preserves attempts, `regenerations` (`maxRegenerations` defaults to `2` per challenge attempt window), any unattempted active challenge, and cooldown, and delayed notifications cannot change a newer challenge or clear a newer cooldown. Within a process the cooldown runs on the monotonic clock (`CLOCK_MONOTONIC_RAW`), and when configured with a `SecureKeyValueStore` (`KeychainKeyValueStore`) the plugin also persists monotonic uptime metadata alongside attempts, `regenerations`, and `activeChallenge` so moving the device clock neither skips nor extends an active cooldown within a process or across same-boot relaunches. Without a `SecureKeyValueStore`, limits remain per process. `.parentalGate` defaults to `allowsNegativeAnswers: false` (`.numberPad`) so the minus key is withheld unless opted in. This protects the normal UI flow and rapid submissions; code that controls the process can still mutate client state or read the expected answer, and on-device state remains resettable (non-persisted limits clear on relaunch, and even `KeychainKeyValueStore` — which survives app deletion and reinstall on the iOS/macOS data-protection Keychain — can be reset via device wipe or Keychain access on a user-controlled device).

**Why.** This gate exists to satisfy App Review's requirement that a child cannot casually stumble into an external link, a purchase flow, or an age-inappropriate destination. Apple's guidance is explicitly about intent, not cryptography: the barrier needs to be beyond a small child's ability, not beyond an adult's. Anything stronger — a server round trip, a real credential — makes the app worse for the parent it is meant to serve.

**If you need a hard guarantee.** You are describing account-level parental controls, not a gate: a real adult identity, verified server-side, with the restricted capability enforced by the backend rather than hidden by the UI. Consider Apple's Family Controls and Screen Time APIs, or Ask to Buy for purchases, all of which are enforced outside your process.

## 3. The paywall gate is client state

`PaywallState.isGateSatisfied` is `isPro || hasPermanentLicense || trial.isActive` (`isPaid || trial.isActive`). Those stored properties are `public internal(set) var` on a struct that lives in app state, preventing accidental direct writes outside `SwiduxPaywall`, though client process memory or storage remains inspectable on a device the user controls. The gate reflects what the entitlement provider last said; it does not prove it.

In `SwiduxStoreKitPaywall`, app-level free trials can anchor on Apple-signed `AppTransaction.shared` (`originalPurchaseDate`) only when `AppTransaction.environment == .production` (and grandfathering likewise applies only to verified `.production` transactions), without calling `AppTransaction.refresh()` automatically, backed by a required `SecureKeyValueStore` fallback (`KeychainKeyValueStore`). Alongside its persisted trial start date, `StoreKitPaywallService` maintains a persisted high-water wall-clock timestamp in the `SecureKeyValueStore` paired with in-memory monotonic (`ContinuousClock`) floors for app-level trials — and consults that persisted high-water for native StoreKit introductory free trials when an app-level `Trial` is configured — so rewinding the device clock past `clockSkewTolerance` immediately expires or disqualifies an active trial. Auto-renewable subscriptions also track in-memory per-transaction monotonic (`ContinuousClock`) and wall-clock floors (while paid subscriptions intentionally ignore the persisted trial high-water so a prior Keychain clock spike cannot lock out a paying subscriber), preventing within-process clock rollbacks from keeping expired subscriptions, in-flight purchases, or per-group billing grace periods active. Always pass `KeychainKeyValueStore` rather than `UserDefaults` so deleting the app or editing a plist does not reset the trial.

`ResilientPaywallService` deliberately widens this: it vouches for a cached last-known-good entitlement while the provider is unreachable, so a transient network failure never presents a paying user as free (while still expiring cached entries and active trials once `maxCacheAge` or their deadline passes, pairing a persisted `lastSeenAt` high-water timestamp in `KeychainKeyValueStore` with an in-memory monotonic `ContinuousClock` floor against wall-clock rollback). Its *Threat model* section spells out what the cache does and does not defend against — back it with `KeychainKeyValueStore` rather than `UserDefaults`, because a plist is user-editable and restorable from a doctored backup. See <doc:HowToAddAPaywall> and <doc:PluginPaywallReference>.

**Why.** Client-side entitlement state is what makes the UI fast and correct offline. A paid user on a plane must keep their features. The cost of that is that the same state is forgeable on a device someone fully controls — and no client-side design fixes it, because the attacker owns the process. Obfuscation only raises the effort; it does not change the outcome.

**If you need a hard guarantee.** Validate server-side. Anything with real marginal cost — server compute, model inference, licensed content, a shared quota — must check entitlement at the point of service, using the receipt or provider webhook, not the client's opinion of itself. Use `isGateSatisfied` to decide what the UI offers, and your backend to decide what it delivers. For purely local features, the client gate is proportionate and fine.

## 4. `KeychainKeyValueStore` is for opaque identifiers, not secrets

The store is built for anonymous device identity that should survive reinstall — a UUID that lets analytics correlate sessions in an app with no accounts. It uses the data-protection keychain and never triggers a user-facing prompt, precisely *because* it requests no `kSecAttrAccessControl`: no Touch ID, Face ID, or password challenge. The default accessibility is `afterFirstUnlockThisDeviceOnly`, so items stay readable in the background and are excluded from iCloud Keychain sync and device migration.

**Why.** The type is tuned for things that must be silently readable at launch, on a background wake, before any user interaction. Biometric gating is incompatible with that access pattern by construction.

**If you need a hard guarantee.** For material that genuinely warrants a user presence check — an auth token, a decryption key, anything whose disclosure is a real loss — request the Keychain directly with a `SecAccessControl` specifying `.userPresence` or `.biometryCurrentSet`, and choose a stricter accessibility class such as `whenPasscodeSetThisDeviceOnly`. That is a different access pattern with a different API, and it should be, so don't route it through this store's `Codable` convenience surface.

## 5. Remote config is trusted infrastructure

Both remote-config channels — the killswitch and feature flags — are hardened in transit and against malformed or hostile payloads:

- **Ephemeral HTTP sessions by default.** When `session:` is omitted (`nil`), both `KillswitchService.live` and `HTTPFeatureFlagsService` use a shared ephemeral `URLSession` with `urlCache`, `httpCookieStorage`, and `urlCredentialStorage` set to `nil` so config fetches do not leak into shared URL caches.
- **HTTPS is enforced by precondition**, not by convention, regardless of the host app's ATS settings. Redirects cannot downgrade HTTPS; development HTTP redirects cannot escape to external HTTP. Plain `http` is permitted only for `localhost` / `127.0.0.1` / `::1` development servers (and loopback endpoints emit a Release-build `fault` log).
- **Responses are capped (64 KB / `65_536` bytes for killswitch; 1 MB / `1_000_000` bytes for feature flags)** and the cap is enforced *during* transfer: the status is checked before the body is read, a declared `Content-Length` over the cap is rejected outright, and otherwise bytes accumulate chunk by chunk with the transfer aborted the moment the count exceeds the limit. The process never buffers a hostile payload whole. Both channels share one implementation (`BoundedResponse`) rather than a copy each — a size guard that exists twice is one a fix can be applied to once.
- **Fetches have a wall-clock deadline** (`fetchTimeout`, 10 s by default) covering headers and body together. `URLRequest.timeoutInterval` alone is an idle timeout that every packet resets, so an endpoint or middlebox trickling a byte at a time could otherwise hold a fetch open for days — keeping the killswitch from its cached verdict and feature flags from ever refreshing again that session.
- **Config-side versions parse strictly** as full `major.minor.patch`, while the app's own `CFBundleShortVersionString` parses leniently — a deliberate asymmetry, since you control the config but not the shape of a marketing version string.
- **Update URLs are scheme-allowlisted and credential-free** (`https`, `itms-apps`, and `macappstore`, with a non-empty host and no userinfo `user`/`password`). A config carrying any other scheme or embedded credentials yields no openable URL, and the blocker renders without an Update button rather than with a dead or spoofed one.
- **Feature flag documents cap flag counts at `2_048`** and sanitize/cap unknown-type diagnostics at five entries per decode plus a remainder count.
- **Telemetry logs redact sensitive fields and cap/escape rendered output.** `FlagExposure` redacts `bucketingID` in `CustomStringConvertible`, while `ConsoleAnalyticsService` escapes control characters (`\n`, `\r`, `\t`, ANSI C0/C1 escapes, `U+2028`/`U+2029`), caps logged string values at 512 characters, and bounds collection length (`32`) and nesting depth (`8`) to prevent forged or flooding log entries.

What none of that changes: **the blocker's title and message are arbitrary remote-controlled text rendered over a non-dismissible, interaction-disabling overlay.** Whoever can write your config can display whatever they like, full-screen, with the app unusable behind it.

**Why.** That is the feature. A blocker you cannot dismiss is the only kind that works, and copy has to be editable without an app release or you cannot explain an outage as it unfolds.

**What to do.** Treat the config endpoint as production infrastructure with the same care as your deploy pipeline: locked-down write access, change review, and an audit trail. The transport is protected; the *authority* is whoever can publish to that URL. If that set of people is larger than the set who can ship a release, the killswitch is the weaker link.

### 5a. The killswitch cache is a second input path, and it is on disk

The endpoint is not the only way a config becomes a verdict. `KillswitchService.live` persists the last successful fetch and reads it back on any fetch failure — including the very first one, so an app launched offline that has *never* fetched anything still evaluates whatever is on disk. A file that decodes is a verdict.

Two things narrow that path:

- The cache lives in a **bundle-scoped subdirectory** of the caches directory, not at a fixed shared filename. This matters on a non-sandboxed macOS build, where `.cachesDirectory` is `~/Library/Caches` for the whole user account: an unscoped name meant every Swidux app read every other's blocked verdict. On iOS, and on a sandboxed macOS app, the caches directory is already per-container.
- The cached payload **records the endpoint it came from**, and a payload written for a different one reads as absent. Repointing your endpoint invalidates the cache rather than inheriting it.

**What that does not do.** It is not an authenticated file. On a platform where the caches directory isn't sandboxed, a process running as the user can write it, and one that knows your endpoint URL can put a `blocked` verdict there. There is no client-side fix — a key shipped in the binary is a key the same process can read.

**If you need a hard guarantee.** The same answer as §5: enforce retirement server-side and let the blocker explain it. An attacker who can write files as your user has already won on a desktop; what this scoping buys you is that ordinary co-installed apps, and your own earlier endpoints, cannot block you by accident.

## 6. The dev services log publicly, on purpose

`ConsoleAnalyticsService` logs the analytics user ID and full property bags at `privacy: .public` to the unified log. `RecordingAnalyticsService` retains every analytics call in memory with unsanitized event names and properties for test and preview assertions. `SimulatedPaywallService` grants entitlements with nothing charged and no receipt.

All three are supported in Release builds so TestFlight and QA can exercise the real pipelines without an SDK or a vendor commitment — and all three emit `logger.fault` at init in Release as a submission tripwire, loud and greppable in Console and a sysdiagnose during submission prep.

**Why.** Deferring the vendor decision is a stated goal: you should be able to build, ship internally, and validate an entire analytics or paywall integration before choosing a provider. Public logging and in-memory recording are what make that debuggable, so they are deliberate rather than accidental — and the tripwire is the guardrail that keeps a deliberate development choice from becoming an accidental shipping one.

**Before you submit.** Check for all three faults in a Release build and swap in real services (`NoOpAnalyticsService` for no-op analytics, or your production backend service). Replacing them is the usual two-line change in `Store.configured()`. See <doc:HowToAddAnalytics> and <doc:HowToAddAPaywall>.

## Topics

### Related

- <doc:DesignPrinciples>
- <doc:HowToAddAVersionKillswitch>
- <doc:HowToAddAParentalGate>
- <doc:HowToAddAPaywall>
- <doc:KeyValueStoreGuide>
