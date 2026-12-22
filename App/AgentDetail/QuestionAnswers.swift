import Foundation
import RedcarModel

/// What has been chosen and typed so far.
struct QuestionAnswers: Equatable {
    private(set) var chosen: [String: [String]] = [:]
    private(set) var words: [String: String] = [:]

    func isChosen(_ option: Agent.Question.Option, for question: Agent.Question) -> Bool {
        chosen[question.text]?.contains(option.label) == true
    }

    mutating func choose(_ option: Agent.Question.Option, for question: Agent.Question) {
        guard question.allowsSeveral else {
            chosen[question.text] = [option.label]
            words[question.text] = nil
            return
        }
        if isChosen(option, for: question) {
            chosen[question.text]?.removeAll { $0 == option.label }
        } else {
            chosen[question.text, default: []].append(option.label)
        }
    }

    /// Own words replace a single choice, and add to several.
    mutating func write(_ text: String, for question: Agent.Question) {
        words[question.text] = text
        if !question.allowsSeveral, !text.isEmpty { chosen[question.text] = nil }
    }

    /// Answers by question, in the order the options are listed. Nil until every question has one.
    func complete(_ questions: [Agent.Question]) -> [String: [String]]? {
        var result: [String: [String]] = [:]
        for question in questions {
            var answer = question.options.map(\.label).filter { chosen[question.text]?.contains($0) == true }
            let own = (words[question.text] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !own.isEmpty { answer.append(own) }
            guard !answer.isEmpty else { return nil }
            result[question.text] = answer
        }
        return result
    }

    /// The answers as one piece of text, for a standing answer.
    func inWords(_ questions: [Agent.Question]) -> String {
        guard let answers = complete(questions) else { return "" }
        return questions.map { question in
            let answer = (answers[question.text] ?? []).joined(separator: ", ")
            return questions.count == 1 ? answer : "\(question.header.isEmpty ? question.text : question.header): \(answer)"
        }.joined(separator: "\n")
    }
}
