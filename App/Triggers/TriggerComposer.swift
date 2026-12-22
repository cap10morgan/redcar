import RedcarModel
import SwiftUI

/// "Describe a trigger": one sentence in, a draft to review out.
struct TriggerComposer: View {
    let host: HostModel
    let showsExamples: Bool
    let review: (TriggerDraft) -> Void

    @State private var text = ""
    @State private var writing: Task<Void, Never>?
    @State private var problem: String?
    @FocusState private var isFocused: Bool

    private static let examples: [(title: String, sentence: String)] = [
        ("Implement my tickets", "When a Jira ticket assigned to me moves to In Progress, start an agent to implement it"),
        ("Review pull requests", "When someone asks for my review on GitHub, review it and ask me what to do with the findings"),
        ("Post review findings", "When an agent finishes a review and asks what to do next, tell it to post the six most important findings as concise questions"),
        ("Watch my checks", "Tell me when checks fail on one of my pull requests"),
    ]

    var body: some View {
        if writing == nil {
            SentenceField(prompt: "Describe a trigger", label: "Describe a trigger", text: $text, submit: write)
                .font(.title3)
                .focused($isFocused)
                .padding(.vertical, 4)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Claude is writing it. Nothing is on until you say so.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { writing?.cancel(); writing = nil }
                }
            }
            .padding(.vertical, 4)
        }
        if let problem {
            ProblemLabel(problem)
        }
        if showsExamples, text.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { examples(0..<4) }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { examples(0..<2) }
                    HStack(spacing: 8) { examples(2..<4) }
                }
                VStack(alignment: .leading, spacing: 8) { examples(0..<4) }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(.secondary)
            #if os(iOS)
            .controlSize(.small)
            #endif
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Examples")
        }
    }

    private func examples(_ range: Range<Int>) -> some View {
        ForEach(Self.examples[range], id: \.title) { example in
            Button(example.title) {
                text = example.sentence
                isFocused = true
            }
            .fixedSize()
            .accessibilityHint("Fills in the description so you can change it")
            .help(example.sentence)
        }
    }

    private func write() {
        let sentence = text.withoutPadding
        guard !sentence.isEmpty else { return }
        problem = nil
        writing = Task {
            do {
                let result = try await host.perform(.draftTrigger(sentence, revising: nil))
                guard !Task.isCancelled else { return }
                if case .draft(let draft) = result {
                    review(draft)
                    text = ""
                }
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
            }
            writing = nil
        }
    }
}
