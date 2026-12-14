//
//  ParentalGateModifier.swift
//  SwiduxParentalGate
//
//  Cross-platform SwiftUI sheet presentation wired to ParentalGateStateObserver.
//

public import Swidux
public import SwiftUI

extension View {
    /// Presents a built-in parental-gate sheet while `gate.isPresented` is
    /// `true`, dispatching ``ParentalGateAction/dismiss`` when closed.
    ///
    /// - Parameters:
    ///   - store: The app's root ``/Swidux/Store``.
    ///   - gate: Key path to the observed `ParentalGateStateObserver` slice.
    ///   - allowsNegativeAnswers: Controls keyboard layout (`numbersAndPunctuation`
    ///     when `true`, `numberPad` when `false`). Defaults to `false`.
    ///   - toRootAction: Lifts a ``ParentalGateAction`` into `RootAction`.
    /// - Returns: A view that presents the parental-gate prompt when requested.
    public func parentalGate<RootState: SwiduxObservable, RootAction: Sendable>(
        store: Store<RootState, RootAction>,
        state gate: KeyPath<RootState.Observer, ParentalGateStateObserver>,
        allowsNegativeAnswers: Bool = false,
        action toRootAction: @escaping @MainActor (ParentalGateAction) -> RootAction
    ) -> some View {
        parentalGate(store: store, state: gate, action: toRootAction) {
            ParentalGateStoreSheet(
                store: store,
                gate: gate,
                allowsNegativeAnswers: allowsNegativeAnswers,
                toRootAction: toRootAction
            )
        }
    }

    /// Presents a custom parental-gate sheet while `gate.isPresented` is
    /// `true`, dispatching ``ParentalGateAction/dismiss`` when closed.
    ///
    /// - Parameters:
    ///   - store: The app's root ``/Swidux/Store``.
    ///   - gate: Key path to the observed `ParentalGateStateObserver` slice.
    ///   - toRootAction: Lifts a ``ParentalGateAction`` into `RootAction`.
    ///   - content: Builder creating the custom parental-gate sheet view.
    /// - Returns: A view that presents `content` while `gate.isPresented` is
    ///   `true`.
    public func parentalGate<RootState: SwiduxObservable, RootAction: Sendable, Content: View>(
        store: Store<RootState, RootAction>,
        state gate: KeyPath<RootState.Observer, ParentalGateStateObserver>,
        action toRootAction: @escaping @MainActor (ParentalGateAction) -> RootAction,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) -> some View {
        sheet(
            isPresented: store.binding(
                isPresented: gate.appending(path: \.isPresented),
                dismiss: toRootAction(.dismiss)
            ),
            content: content
        )
    }

    /// Presents a built-in parental-gate sheet driven directly by an observed
    /// `ParentalGateStateObserver` slice.
    ///
    /// - Parameters:
    ///   - gate: Observed `ParentalGateStateObserver` slice.
    ///   - allowsNegativeAnswers: Controls keyboard layout (`numbersAndPunctuation`
    ///     when `true`, `numberPad` when `false`). Defaults to `false`.
    ///   - onAction: Dispatches a ``ParentalGateAction`` back into the store.
    /// - Returns: A view that presents the parental-gate prompt while
    ///   `gate.isPresented` is `true`.
    public func parentalGate(
        state gate: ParentalGateStateObserver,
        allowsNegativeAnswers: Bool = false,
        onAction: @escaping @MainActor (ParentalGateAction) -> Void
    ) -> some View {
        parentalGate(state: gate, onAction: onAction) {
            ParentalGateSheetContent(
                gate: gate,
                allowsNegativeAnswers: allowsNegativeAnswers,
                onAction: onAction
            )
        }
    }

    /// Presents a custom parental-gate sheet driven directly by an observed
    /// `ParentalGateStateObserver` slice.
    ///
    /// - Parameters:
    ///   - gate: Observed `ParentalGateStateObserver` slice.
    ///   - onAction: Dispatches a ``ParentalGateAction`` back into the store.
    ///   - content: Builder creating the custom parental-gate sheet view.
    /// - Returns: A view that presents `content` while `gate.isPresented` is
    ///   `true`.
    public func parentalGate<Content: View>(
        state gate: ParentalGateStateObserver,
        onAction: @escaping @MainActor (ParentalGateAction) -> Void,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) -> some View {
        let isPresented = Binding(
            get: { gate.isPresented },
            set: { presented in
                if !presented, gate.isPresented {
                    onAction(.dismiss)
                }
            }
        )
        return sheet(isPresented: isPresented, content: content)
    }
}

private struct ParentalGateStoreSheet<RootState: SwiduxObservable, RootAction: Sendable>: View {
    let store: Store<RootState, RootAction>
    let gate: KeyPath<RootState.Observer, ParentalGateStateObserver>
    let allowsNegativeAnswers: Bool
    let toRootAction: @MainActor (ParentalGateAction) -> RootAction

    var body: some View {
        ParentalGateSheetContent(
            gate: store.observer[keyPath: gate],
            allowsNegativeAnswers: allowsNegativeAnswers
        ) { action in
            store.send(toRootAction(action))
        }
    }
}

private func isUnicodeBidiScalar(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.value {
    case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
        true
    default:
        false
    }
}

func parseParentalAnswer(_ raw: String) -> Int? {
    var cleaned = String.UnicodeScalarView()
    cleaned.reserveCapacity(raw.unicodeScalars.count)
    for scalar in raw.unicodeScalars where !isUnicodeBidiScalar(scalar) {
        cleaned.append(scalar)
    }
    let trimmed = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    var normalized = ""
    var scalars = trimmed.unicodeScalars[...]
    if let first = scalars.first {
        if first == "-" || first == "\u{2212}" || first == "\u{FF0D}" {
            normalized.append("-")
            scalars = scalars.dropFirst()
        } else if first == "+" || first == "\u{FF0B}" {
            scalars = scalars.dropFirst()
        }
    }
    guard !scalars.isEmpty else { return nil }
    for scalar in scalars {
        guard scalar.properties.numericType == .decimal,
            let numeric = scalar.properties.numericValue,
            let digit = Int(exactly: numeric),
            (0...9).contains(digit)
        else { return nil }
        normalized.append(String(digit))
    }
    return Int(normalized)
}

func parentalGateCooldownSeconds(until cooldownUntil: Date, now: Date) -> Int {
    let rawSeconds = ceil(cooldownUntil.timeIntervalSince(now))
    guard rawSeconds.isFinite, rawSeconds > 0 else { return 0 }
    if rawSeconds >= Double(Int.max) { return Int.max }
    return Int(rawSeconds)
}

private struct ParentalGateSheetContent: View {
    let gate: ParentalGateStateObserver
    let allowsNegativeAnswers: Bool
    let onAction: @MainActor (ParentalGateAction) -> Void

    @State private var answerText = ""
    @State private var showWrongAnswerFeedback = false

    #if os(watchOS)
    private let sheetPadding: CGFloat = 12
    private let sectionSpacing: CGFloat = 10
    #else
    private let sheetPadding: CGFloat = 24
    private let sectionSpacing: CGFloat = 16
    #endif

    private var parsedAnswer: Int? {
        parseParentalAnswer(answerText)
    }

    var body: some View {
        Group {
            #if os(macOS)
            ViewThatFits(in: .vertical) {
                sheetBody
                ScrollView {
                    sheetBody
                }
            }
            .frame(minWidth: 320)
            #else
            ScrollView {
                sheetBody
            }
            .scrollBounceBehavior(.basedOnSize)
            #endif
        }
        #if !os(watchOS) && !os(tvOS)
        .presentationDetents([.medium, .large])
        .presentationSizing(.fitted)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .onChange(of: gate.challenge) { _, _ in
            answerText = ""
        }
        .onChange(of: gate.rejectionCount) { _, _ in
            showWrongAnswerFeedback = !gate.isInCooldown
        }
        .onChange(of: gate.isInCooldown) { _, inCooldown in
            if inCooldown {
                showWrongAnswerFeedback = false
            }
        }
        .onChange(of: answerText) { _, newValue in
            if !newValue.isEmpty {
                showWrongAnswerFeedback = false
            }
        }
    }

    private var sheetBody: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            Text("Ask a Parent")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            if !gate.isInCooldown, let challenge = gate.challenge {
                Text("What is \(challenge.prompt)?")
                    .font(.title2.monospacedDigit())
                    .fontWeight(.semibold)
            }

            if gate.isInCooldown, let cooldownUntil = gate.cooldownUntil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = parentalGateCooldownSeconds(
                        until: cooldownUntil,
                        now: context.date
                    )
                    if seconds > 0 {
                        let unit = seconds == 1 ? "second" : "seconds"
                        let accessibleMessage = "Too many incorrect attempts. Try again in \(seconds) \(unit)."
                        Text("Too many incorrect attempts. Try again in \(seconds)s.")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(accessibleMessage)
                            .accessibilityAddTraits(.updatesFrequently)
                    } else {
                        Text("Too many incorrect attempts. Try again in a moment.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if showWrongAnswerFeedback {
                Text("Incorrect answer. Try again.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 8) {
                TextField("Answer", text: $answerText)
                    #if !os(tvOS) && !os(watchOS)
                .textFieldStyle(.roundedBorder)
                    #endif
                    #if os(iOS) || os(tvOS) || os(visionOS)
                .keyboardType(allowsNegativeAnswers ? .numbersAndPunctuation : .numberPad)
                #endif
                .autocorrectionDisabled()
                .disabled(gate.isInCooldown)
                .onSubmit(submitAnswer)
                .accessibilityLabel("Answer")
                .accessibilityHint("Enter the number that solves the math problem.")

                Button(action: regenerate) {
                    Label("New problem", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(!gate.canRegenerate)
                .accessibilityLabel("New problem")
                .accessibilityHint("Generates a different math problem.")
            }

            ViewThatFits(in: .horizontal) {
                HStack {
                    cancelButton(fillsWidth: false)
                    Spacer()
                    submitButton(fillsWidth: false)
                }

                VStack(spacing: 8) {
                    submitButton(fillsWidth: true)
                    cancelButton(fillsWidth: true)
                }
            }
        }
        .padding(sheetPadding)
    }

    private func cancelButton(fillsWidth: Bool) -> some View {
        Button(action: dismiss) {
            Text("Cancel")
                .frame(minWidth: 44, maxWidth: fillsWidth ? .infinity : nil, minHeight: 44)
        }
        #if !os(tvOS) && !os(watchOS)
        .keyboardShortcut(.cancelAction)
        #endif
        .accessibilityLabel("Cancel")
        .accessibilityHint("Dismisses the parental gate without continuing.")
    }

    private func submitButton(fillsWidth: Bool) -> some View {
        Button(action: submitAnswer) {
            Text("Submit")
                .frame(minWidth: 44, maxWidth: fillsWidth ? .infinity : nil, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .disabled(gate.isInCooldown || parsedAnswer == nil)
        #if !os(tvOS) && !os(watchOS)
        .keyboardShortcut(.defaultAction)
        #endif
        .accessibilityLabel("Submit answer")
        .accessibilityHint("Checks your answer and continues if correct.")
    }

    private func submitAnswer() {
        guard !gate.isInCooldown, let answer = parsedAnswer else { return }
        answerText = ""
        onAction(.submitAnswer(answer))
    }

    private func regenerate() {
        showWrongAnswerFeedback = false
        onAction(.regenerateChallenge)
    }

    private func dismiss() {
        onAction(.dismiss)
    }
}
