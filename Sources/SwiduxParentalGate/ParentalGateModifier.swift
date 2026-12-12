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
    ///   - toRootAction: Lifts a ``ParentalGateAction`` into `RootAction`.
    /// - Returns: A view that presents the parental-gate prompt when requested.
    public func parentalGate<RootState: SwiduxObservable, RootAction: Sendable>(
        store: Store<RootState, RootAction>,
        state gate: KeyPath<RootState.Observer, ParentalGateStateObserver>,
        action toRootAction: @escaping @Sendable (ParentalGateAction) -> RootAction
    ) -> some View {
        parentalGate(store: store, state: gate, action: toRootAction) {
            ParentalGateStoreSheet(store: store, gate: gate, toRootAction: toRootAction)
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
        action toRootAction: @escaping @Sendable (ParentalGateAction) -> RootAction,
        @ViewBuilder content: @escaping () -> Content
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
    ///   - onAction: Dispatches a ``ParentalGateAction`` back into the store.
    /// - Returns: A view that presents the parental-gate prompt while
    ///   `gate.isPresented` is `true`.
    public func parentalGate(
        state gate: ParentalGateStateObserver,
        onAction: @escaping (ParentalGateAction) -> Void
    ) -> some View {
        parentalGate(state: gate, onAction: onAction) {
            ParentalGateSheetContent(gate: gate, onAction: onAction)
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
        onAction: @escaping (ParentalGateAction) -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        let isPresented = Binding(
            get: { gate.isPresented },
            set: { presented in
                if !presented {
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
    let toRootAction: @Sendable (ParentalGateAction) -> RootAction

    var body: some View {
        ParentalGateSheetContent(gate: store.observer[keyPath: gate]) { action in
            store.send(toRootAction(action))
        }
    }
}

private struct ParentalGateSheetContent: View {
    let gate: ParentalGateStateObserver
    let onAction: (ParentalGateAction) -> Void

    @State private var answerText = ""

    private var parsedAnswer: Int? {
        Int(answerText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ask a Parent")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            if let challenge = gate.challenge {
                Text("What is \(challenge.prompt)?")
                    .font(.title2.monospacedDigit())
                    .fontWeight(.semibold)
            }

            if gate.isInCooldown, let cooldownUntil = gate.cooldownUntil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = max(0, Int(ceil(cooldownUntil.timeIntervalSince(context.date))))
                    Text("Too many incorrect attempts. Try again in \(seconds)s.")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                TextField("Answer", text: $answerText)
                    #if !os(tvOS) && !os(watchOS)
                .textFieldStyle(.roundedBorder)
                    #endif
                    #if os(iOS) || os(tvOS)
                .keyboardType(.numberPad)
                #endif
                .disabled(gate.isInCooldown)
                .onSubmit(submitAnswer)
                .accessibilityLabel("Answer")
                .accessibilityHint("Enter the number that solves the math problem.")

                Button(action: regenerate) {
                    Label("New problem", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(gate.isInCooldown)
                .accessibilityLabel("New problem")
                .accessibilityHint("Generates a different math problem.")
            }

            HStack {
                Button(action: dismiss) {
                    Text("Cancel")
                        .frame(minWidth: 44, minHeight: 44)
                }
                #if !os(tvOS) && !os(watchOS)
                .keyboardShortcut(.cancelAction)
                #endif
                .accessibilityLabel("Cancel")
                .accessibilityHint("Dismisses the parental gate without continuing.")

                Spacer()

                Button(action: submitAnswer) {
                    Text("Submit")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(gate.isInCooldown || parsedAnswer == nil)
                #if !os(tvOS) && !os(watchOS)
                .keyboardShortcut(.defaultAction)
                #endif
                .accessibilityLabel("Submit answer")
                .accessibilityHint("Checks your answer and continues if correct.")
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(minWidth: 320)
        #endif
        .presentationDetents([.medium])
        .onChange(of: gate.challenge) { _, _ in
            answerText = ""
        }
    }

    private func submitAnswer() {
        guard !gate.isInCooldown, let answer = parsedAnswer else { return }
        answerText = ""
        onAction(.submitAnswer(answer))
    }

    private func regenerate() {
        onAction(.regenerateChallenge)
    }

    private func dismiss() {
        onAction(.dismiss)
    }
}
