# Redcar

Redcar is a native app for Mac, iPhone and iPad that watches the places your work arrives, starts
[Claude Code](https://code.claude.com/docs/en/overview) agents for it, and shows you what they are
doing and what they need from you.

![Redcar on an iPhone with made-up work: the overview, an agent whose work isn’t pushed, and the morning summary](docs/images/iphone.png)

- **Triggers.** Say "when a pull request asks for my review, review it and ask me what to do" in
  your own words. Claude writes the trigger, you check it and turn it on. Triggers can watch Jira,
  GitHub, your agents, the clock, or a script of your own.
- **One overview.** What Redcar is watching, what is being worked on, and what is waiting for you.
- **Nothing forgotten on your Mac.** While an agent's folder has work that isn't pushed, its whole
  conversation turns blue and says what is missing. Edits and pushes you make elsewhere count too.
- **Standing answers.** When an agent asks something you always answer the same way, let Redcar
  answer it from then on.
- **Morning summary.** Yesterday, today and blockers, ready before standup.
- **Every device.** Agents run on your Mac. Your iPhone, iPad and other Macs can steer them.

Agents use your own Claude Code, with its sign-in, settings, skills and MCP servers. Redcar has no
server and no account of its own.

## What you need

- A Mac with macOS 26 or later, and [Claude Code](https://code.claude.com/docs/en/setup), signed in
- Xcode 27 to build it. There is no ready-made download
- For GitHub, the [GitHub CLI](https://cli.github.com), signed in with `gh auth login`
- For Jira, your site's address, your email and an API token
- For an iPhone or iPad, iOS or iPadOS 26 or later

## Install

### On the Mac

```sh
git clone https://github.com/cap10morgan/redcar.git
cd redcar
xcodebuild -scheme Redcar -configuration Release -destination 'platform=macOS' -derivedDataPath build build
cp -R build/Build/Products/Release/Redcar.app /Applications/
```

Triggers only fire while Redcar is open, so turn on "Open at login" in Settings. The same goes for
anything an agent plans to come back to by itself later.

### On an iPhone or iPad

1. Open `Redcar.xcodeproj` in Xcode and select the Redcar target.
2. Under Signing & Capabilities, choose your own team and change the bundle identifier to one of
   your own.
3. Connect the device, choose it as the destination, and run.

With a free Apple account the app stops opening after a week. Run it from Xcode again to renew it.

## First steps

1. Open Redcar on the Mac. Overview says whether Claude Code was found.
2. Add a project: a folder agents can work in, usually a git repository.
3. Open Triggers and describe one, or turn on one that is already there. Everything but the morning
   summary starts off.
4. Or press ⌘N and start an agent yourself.

To see it with made-up work first, run it with `--demo`:

```sh
/Applications/Redcar.app/Contents/MacOS/Redcar --demo
```

To use it from another device, turn on "Let my other devices connect" under Devices on the Mac.
[Devices](docs/devices.md) explains pairing, using it away from home, and what it does and doesn't
protect you from.

## What Redcar won't do by itself

- Turn on a trigger that Claude wrote
- Answer a permission request, unless you chose "Always Allow" for exactly that rule
- Push, or open a pull request
- Delete a worktree with uncommitted or unpushed work

## What it leaves out on purpose

- **No terminal inside the app.** On the Mac, open an agent's folder in Terminal, or carry on with
  its conversation in Claude Code there.
- **No alerts on a locked iPhone or iPad.** iOS soon pauses apps that aren't open, and waking them
  takes a server, which Redcar doesn't have. You see what is waiting when you open it. Alerts on the
  Mac work whenever Redcar is running.
- **Only Claude Code.** No other agents.

## Working on Redcar

[CLAUDE.md](CLAUDE.md) has the rules, the layout and the commands. Redcar uses Apple's frameworks
and nothing else.

[MIT license](LICENSE)
