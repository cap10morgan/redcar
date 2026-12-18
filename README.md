# Redcar

An open-source AI software factory for macOS. Redcar watches for events in the tools you
already use and starts [Claude Code](https://claude.com/claude-code) to act on them.

Examples of what it is being built to do:

- A Jira ticket is assigned to you and moved to In Progress, so Claude Code starts on it.
- A pull request asks for your review, so Claude Code prepares a first pass.
- CI fails in GitHub Actions, so Claude Code looks into the failure.

Triggers and actions come from plugins. Plugins live in
`~/Library/Application Support/Redcar/plugins` and load while the app is running.

> **Status: early skeleton.** The app opens a window with placeholder screens. Plugins,
> triggers and Claude Code sessions are not built yet.

## Requirements

- macOS 14 or later
- Xcode 15 or later (or the matching Swift toolchain)
- Claude Code, for anything beyond opening the window

## Build and run

```sh
swift run Redcar          # build and launch
swift test                # run the tests
scripts/bundle.sh         # build build/Redcar.app
```

You can also open `Package.swift` in Xcode and run the `Redcar` scheme.

## Layout

| Path | What it is |
| --- | --- |
| `Sources/Redcar` | The SwiftUI app. Views only. |
| `Sources/RedcarCore` | Plugins, triggers and Claude Code sessions. Pure Foundation, no SwiftUI. |
| `Tests/RedcarCoreTests` | Tests for `RedcarCore`. |

## Contributing

Read [CLAUDE.md](CLAUDE.md) first. It holds the project's rules, for people and for
Claude Code alike.

## License

[MIT](LICENSE)
