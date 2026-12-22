@testable import Redcar
import Foundation
import RedcarModel
import Testing

@Suite struct UnpushedWordsTests {
    private func agent(_ unpushed: Agent.Unpushed?, ownWorktree: Bool = true) -> Agent {
        Agent(title: "Fix the cart", reason: .person(device: nil), state: .finished, activity: "Done", projectPath: "/tmp/shop", workingPath: ownWorktree ? "/tmp/shop-x" : nil, unpushed: unpushed)
    }

    @Test func saysExactlyWhatIsMissing() {
        #expect(UnpushedWords.what(.init(files: 1, commits: 0)) == "1 file not committed")
        #expect(UnpushedWords.what(.init(files: 3, commits: 2)) == "3 files not committed, 2 commits")
        #expect(UnpushedWords.what(.init(files: 0, commits: 1)) == "1 commit")
        #expect(UnpushedWords.what(.init(files: 0, commits: 1, away: 1)) == "1 commit on another branch")
        #expect(UnpushedWords.what(.init(files: 0, commits: 3, away: 2)) == "1 commit, 2 commits on another branch")
        #expect(UnpushedWords.what(.init(files: 0, commits: 0, stashes: 1, inside: 2)) == "1 stash, work in 2 repositories inside it")
    }

    @Test func whatAPushLeavesBehindIsSaid() {
        #expect(UnpushedWords.leftBehind(.init(files: 2, commits: 1)).isEmpty && UnpushedWords.leftBehind(nil).isEmpty)
        #expect(UnpushedWords.leftBehind(.init(files: 0, commits: 2, away: 1, stashes: 1, inside: 1)).count == 3)
        #expect(Agent.Unpushed(files: 0, commits: 2, away: 1).canBeSent && Agent.Unpushed(files: 1, commits: 0).canBeSent)
        #expect(!Agent.Unpushed(files: 0, commits: 1, away: 1, stashes: 1, inside: 1).canBeSent)
    }

    @Test func isQuietOnlyWhenThereIsNothingOrNobodyKnows() {
        #expect(UnpushedWords.what(.init(files: 0, commits: 0)) == nil && !agent(.init(files: 0, commits: 0)).hasUnpushedWork)
        #expect(UnpushedWords.what(nil) == nil && !agent(nil).hasUnpushedWork)
        #expect(agent(.init(files: 0, commits: 1)).hasUnpushedWork && agent(.init(files: 1, commits: 0, hasRemote: false)).hasUnpushedWork)
    }

    @Test func notKnowingIsSaidToo() {
        let nothing = Agent.Unpushed(files: 0, commits: 0, isUnsure: true), some = Agent.Unpushed(files: 1, commits: 0, isUnsure: true)
        #expect(agent(nothing).hasUnpushedWork)
        #expect(UnpushedWords.title(nothing) == "Maybe not pushed" && UnpushedWords.what(nothing) == "git can’t read this folder")
        #expect(UnpushedWords.title(some) == "Not pushed" && UnpushedWords.what(some) == "1 file not committed, git can’t read this folder")
    }

    @MainActor @Test func noListHidesIt() {
        var old = agent(.init(files: 1, commits: 0))
        old.updatedAt = .now.addingTimeInterval(-90 * 3600)
        #expect(!AgentGroups.isOld(old, now: .now))
        #expect(AgentGroups.matches(old, "pushed"))
        old.unpushed = .init(files: 0, commits: 0)
        #expect(AgentGroups.isOld(old, now: .now) && !AgentGroups.matches(old, "pushed"))
    }

    @Test func aSharedFolderAndAMissingRemoteAreNamed() {
        #expect(UnpushedWords.onPage(agent(.init(files: 2, commits: 0))) == "2 files not committed")
        #expect(UnpushedWords.onPage(agent(.init(files: 2, commits: 0), ownWorktree: false)) == "2 files not committed in shop")
        #expect(UnpushedWords.onPage(agent(.init(files: 0, commits: 1, hasRemote: false))) == "1 commit. This project has no remote to push to.")
    }
}
