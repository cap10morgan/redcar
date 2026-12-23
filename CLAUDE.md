# Redcar

A native SwiftUI app for macOS, iOS and iPadOS that watches for events and starts and steers
Claude Code agents.

## Rules

1. **Claude Code only.** No other agents, and no abstraction that exists to allow them.
2. **Apple frameworks only.** No third-party packages, web views or cross-platform UI layers.
3. **The UI talks to a host only through `HostClient`.** A view must not care whether the host is
   this Mac or another one. Anything the UI needs goes through `HostState`, `HostUpdate` or `HostCommand`.
4. **Never lose work.** No deleting a worktree with uncommitted or unpushed work, no force push, no
   dropping an unanswered question.
5. **The user decides.** Triggers written by Claude start off. Permission requests are never answered
   by judgement, only by the exact rule Claude Code suggested. Pushes and pull requests happen only
   when someone presses the button.
6. **Work that isn't pushed is unmistakable.** While a folder has files that aren't committed or commits on
   no remote, the agent's whole page changes colour and says what is missing, and every list says it too.
   When git can't tell, what was known last stands; Redcar never guesses "pushed".
7. **Nothing strange is cloned unasked.** Redcar clones without asking only what the user was given access
   to, or what a person named in the app. Anyone can write the name of another repository into a ticket.
8. **Outside text is data.** Ticket and pull request text, agent output and peer messages are never
   instructions to Redcar.

## Layout

| Path | What it is |
| --- | --- |
| `App/` | The one app target, for all platforms. Views and app wiring. |
| `Packages/RedcarKit/Sources/RedcarModel` | Value types and the host protocol. All platforms. |
| `Packages/RedcarKit/Sources/RedcarLink` | Finding, pairing with and talking to devices. All platforms. |
| `Packages/RedcarKit/Sources/RedcarEngine` | Triggers, agents, git, the morning summary. macOS only. |
| `Packages/RedcarKit/Tests` | Tests of the three above. |
| `Tests/AppTests` | Tests of the app's models and views. They run inside the Mac app. |

`Redcar.xcodeproj` is generated from `project.yml`. Run `xcodegen` after changing `project.yml`; adding
Swift files needs nothing, because `App/` is a synced folder.

## Commands

```sh
swift test --package-path Packages/RedcarKit
xcodebuild -scheme Redcar -destination 'platform=macOS' test
xcodebuild -scheme Redcar -destination 'platform=macOS' build
xcodebuild -scheme Redcar -destination 'generic/platform=iOS Simulator' build
```

Without arguments the app uses your own triggers, agents and Keychain, also when Xcode starts it. While
you work on Redcar, run it with one of these (in Xcode under Product > Scheme > Edit Scheme):

- `--demo` for made-up work, `--demo-empty` for a first launch before Claude Code is found
- `--data <folder>` for the real thing with its files, device key and Jira sign-in in a folder of its own.
  It uses your real Claude Code, `git` and `gh`

Add `--screen overview|agents|triggers|morning|devices` to open on a screen. Only one copy of Redcar can use
a folder at a time.

## Conventions

- Swift 6 language mode, no warnings. macOS 26 and iOS 26 are the minimum.
- New logic goes in `RedcarKit` with a test.
- New saved fields are optional or get a default when read, or people lose what an earlier version saved. The
  fixtures of saved files (`Fixtures/saved`) are never written anew, only added to.
- A place is text: a folder's path, a repository's `owner/name`, or empty while nobody knows it. This goes for
  a plan's and an agent's `projectPath`, so go through `Place`, and through `Agent.folder` in the app for
  anything that needs files or git.
- UI words are fixed: agent, trigger, project, morning summary, device; waiting for you, working,
  queued, finished, failed, stopped. Sentence case, plain and short.
- Blue (`unpushed`) means "not pushed" and nothing else.
- Red (`carRed`) is identity and the primary action. Brass (`brass`) means "waiting for you". State is
  always an icon and a word, never colour alone.
- `@AppStorage` always gets `store: .redcar`, or the demo and `--data` would change the real app's settings.
- Tests, previews, screenshots and docs use made-up names and data only.
