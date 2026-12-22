#if os(macOS)
import RedcarModel

/// What a new Redcar comes with. Everything is off except the morning summary.
public enum StarterTriggers {
    public static func make() -> [Trigger] {
        let review = Trigger(
            name: "Review pull requests that ask for me",
            when: .github(query: "is:pr is:open draft:false archived:false review-requested:@me"),
            then: .startAgent(AgentPlan(prompt: """
            Review pull request {{url}} by {{author}}: {{title}}

            Check out its branch with “gh pr checkout {{number}}” and read the whole change in context. Look for bugs, missing cases and anything that will be hard to maintain. If the pull request names a ticket, check that it does what the ticket asks.

            List your findings with the most important first, each with the file and line. Don’t post anything on GitHub. When you’re done, ask me what to do next.

            {{details}}
            """, projectPath: ""))
        )
        return [
            Trigger(
                name: "Implement tickets assigned to me",
                when: .jira(query: "assignee = currentUser() AND status = \"In Progress\""),
                then: .startAgent(AgentPlan(prompt: """
                Implement {{key}}: {{title}}

                {{url}}

                {{details}}

                Read the code this touches first. Make the change with tests, run the project’s checks and commit your work. Don’t push or open a pull request. If something important is unclear, ask me before you build on a guess. Finish with a short summary of what you changed.
                """, projectPath: ""))
            ),
            review,
            Trigger(
                name: "After a review, post the top findings",
                when: .agent(.init(moment: .asks, about: "The agent has finished reviewing a pull request and asks what to do next.", fromTrigger: review.id)),
                then: .reply(text: "Post your 6 most important findings on the pull request as concise questions, each on the line it is about. Leave out anything minor.")
            ),
            Trigger(
                name: "Tell me when checks fail on my pull request",
                when: .github(query: "is:pr is:open archived:false author:@me status:failure"),
                then: .notify(text: "Checks failed on {{key}}: {{title}}")
            ),
            Trigger(name: "Morning summary", isOn: true, when: .schedule(.init(hour: 8, minute: 30)), then: .morningSummary),
        ]
    }
}
#endif
