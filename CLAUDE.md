# Redcar

A native macOS SwiftUI app that turns events (Jira, GitHub, and more via plugins) into
Claude Code sessions.

## Rules

1. **Keep it simple and clean.** Prefer the smallest thing that works. No abstraction
   until there are two real uses for it. Delete code rather than keep it "just in case".
2. **Claude Code only.** Redcar drives Claude Code and nothing else. Do not add support
   for other agents or model providers, and do not add an abstraction layer that exists
   to make that possible later.
3. **Native.** Swift and SwiftUI, using Apple frameworks. No web views, no Electron, no
   cross-platform UI layers.
4. **No third-party dependencies** unless there is no reasonable way to do the job with
   Foundation or SwiftUI. Say why in the pull request when adding one.
5. **Extend through plugins.** Triggers and actions for a specific service (Jira, GitHub,
   and so on) belong in a plugin, not in the app or in `RedcarCore`.
6. **Plugins load without a restart.** Nothing may require relaunching the app to add,
   change or remove a plugin.

## Layout

- `Sources/Redcar`: the SwiftUI app. Views and app wiring only.
- `Sources/RedcarCore`: everything else. Pure Foundation, no SwiftUI or AppKit, so it can
  be unit tested.
- `Tests/RedcarCoreTests`: tests for `RedcarCore`.

It is a single Swift Package. There is no `.xcodeproj`; do not add one.

## Commands

```sh
swift build
swift test
swift run Redcar
scripts/bundle.sh   # build/Redcar.app
```

## Conventions

- Minimum macOS is 14. Use current SwiftUI APIs (`NavigationSplitView`, `@Observable`,
  `ContentUnavailableView`) rather than older equivalents.
- New logic in `RedcarCore` comes with a test.
- Comments say why, not what.
