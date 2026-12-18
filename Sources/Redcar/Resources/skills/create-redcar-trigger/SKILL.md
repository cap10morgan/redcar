---
name: create-redcar-trigger
description: Build a new Redcar trigger, or change an installed one, from a conversation with the user; install it into the running Redcar app (loaded without a restart), and offer to publish it to the marketplace. Use when the user runs /create-redcar-trigger or asks to make a Redcar trigger.
---

# Create a Redcar trigger

Redcar is a macOS app that watches for events and starts Claude Code sessions in
response. Each trigger is a plugin: one folder with a `plugin.json` manifest and
a trigger executable. Redcar watches its plugins folder and loads new or changed
plugins immediately, so installing a trigger is just writing the folder. In the
app, triggers are listed by name, grouped by the tool they mainly work with
(their `category`).

## Start here

Arguments: `$ARGUMENTS`

**If the arguments are `edit <id>`**, the user clicked an installed trigger to
change it. Read `~/Library/Application Support/Redcar/plugins/<id>/` (manifest,
trigger script, and the latest entries in its log if there are any), then open
with a two-line summary of what the trigger does today and ask: "How would you
like to modify it?" Make the change in a draft copy, follow the steps below
from step 2, bump `version`, and keep the same `id` so Redcar replaces it in
place. Keep its existing settings working: don't rename or drop config keys
unless the change needs it, and say so if it does.

**Otherwise** you are building a new trigger. Open by asking the user two questions, in one short message:

1. **What event should fire the trigger?** For example "a Sentry issue is
   assigned to me" or "a PR I opened gets a review with changes requested".
2. **What should Redcar do in response?** That is, what the Claude Code session
   it starts should do, and anything it must not do (push, comment, and so on).

Wait for the answers, then follow the steps below.

## Paths

- Installed plugins: `~/Library/Application Support/Redcar/plugins/<id>/`
- Drafts while building: `~/Library/Application Support/Redcar/plugin-drafts/<id>/`
  (Redcar does not load this folder)
- Working examples to copy from: the bundled triggers `jira-in-progress`,
  `github-issue-in-progress` and `github-review-requested` in the installed plugins folder.
  Read at least one before writing anything.

## Plugin contract

`plugin.json`:

```json
{
  "id": "kebab-case-unique-id",
  "name": "Issue is assigned to me and moved to 'In Progress'",
  "category": "Jira",
  "version": "0.1.0",
  "description": "One or two sentences on when it fires.",
  "config": [
    {"key": "snake_case", "label": "Shown in settings", "type": "string|secret|number|bool|path",
     "required": true, "default": null}
  ],
  "trigger": {"command": ["./trigger.sh"], "mode": "poll", "intervalSeconds": 120, "fireOnFirstRun": false},
  "action": {
    "prompt": "Template using {{event.url}}, {{event.data.<field>}} and {{config.<key>}}",
    "workingDirectory": "{{config.repo_path}}",
    "allowedTools": ["Read", "Grep", "Glob"],
    "permissionMode": "default",
    "autoRun": false
  }
}
```

The full contract is in the Redcar repo at `docs/plugin-format.md` if you need
more than this summary. Leave `autoRun` false (the user starts the session from Sessions) unless the
user asks for runs to start on their own.

The trigger:

- Runs with its plugin folder as the working directory. `mode: "poll"` runs it
  every `intervalSeconds` and expects it to exit; `mode: "stream"` keeps it running.
- Gets each config value as env var `REDCAR_CONFIG_<KEY>` (key upper-cased),
  secrets included, and a writable `REDCAR_STATE_DIR`.
- Prints one JSON event per line to stdout:
  `{"id": "unique-dedupe-key", "title": "short UI text", "url": "...", "data": {...}}`.
  Logs go to stderr and show up in the plugin's log in the app.
- Redcar never fires the same `id` twice, and on a poll plugin's first
  successful run it records ids without firing. It keeps that list in
  `$REDCAR_STATE_DIR/.redcar/`; never delete that folder.

### Signing in

**Signing in must take the fewest steps possible, ideally with nothing for the
user to copy and paste.** Never ask the user to create an API token and paste it
into a settings field when a browser sign-in exists.

- Declare `"login": {"command": ["./login.sh"], "check": ["./check-login.sh"], "logout": ["./logout.sh"]}`.
  Redcar shows a single "Log in" button for the category and runs `login.sh`
  without a terminal (stdin closed), streaming its stdout to the user.
- `login.sh` opens the browser itself (`open <url>`) on the exact page where the
  user approves access. If a one-time code is unavoidable, put it on the
  clipboard first (`pbcopy`, or the CLI's `--clipboard` flag) and say so in one
  line. Request every scope the trigger needs in the same sign-in.
- `check-login.sh` exits 0 and prints "Signed in as <who>", or exits 1 with one
  short line saying why not (not installed, signed out, missing a scope).
- Add `"logout": ["./logout.sh"]` to `login`. `logout.sh` removes only what
  `login.sh` stored (Keychain item, Redcar's own CLI config), never the user's
  own logins, and keeps non-secret settings such as site and email.
- If the sign-in discovers settings (a site, an email, an org), write them as a
  JSON object of strings to `$REDCAR_LOGIN_CONFIG` from both `login.sh` and
  `check-login.sh`, so Redcar fills in the matching empty settings.
- Prefer a browser (OAuth) sign-in that works without a terminal, such as
  GitHub's device flow done with curl (see the GitHub triggers' `login.sh`).
  Interactive CLIs that need a TTY don't work: Redcar runs `login.sh` in the
  background, and the user doesn't want a Terminal window.
- Store credentials in the Keychain (`security add-generic-password`) or the
  CLI's own store, never in Redcar's config files.
- Every trigger in a category shares one login, so reuse the category's existing
  `login.sh` and `check-login.sh` unchanged (copy them from a trigger already in
  that category) unless the new trigger needs more scopes. In that case, update
  them in every trigger of the category.
- When the service has no usable browser sign-in (Atlassian needs a
  server-held secret), use an API token without a paste: `login.sh` opens the
  page where the token is created, watches `pbpaste` for a new token, verifies
  it, saves it to the Keychain and clears the clipboard. See the Jira trigger.

`name` is what the user sees: describe the event in their words, as a short
sentence ("Review PRs when I am requested"). `category` is the tool the trigger
mainly works with, spelled the way the product spells it ("GitHub", "Jira",
"Sentry"). Reuse an existing category's exact spelling when one fits.

## Rules for triggers

1. **Fire on transitions, not on state.** Something that was already true when
   the plugin first runs must not fire. Use the `lib.sh` helper from a bundled
   plugin (copy it into the new plugin folder): build the current list of
   `{key, event}` objects and call `redcar_emit_new_transitions "$state_file" "$current"`.
   It records a baseline on the first poll and afterwards emits only items whose
   `key` was not in the previous poll.
2. **Make `id` unique per occurrence.** If the same thing can happen twice (a PR
   re-requests review, a ticket moves back to In Progress), put something in the
   id that changes each time, such as a timestamp or attempt number.
3. **Fail loudly, never silently empty.** On any API error, exit non-zero before
   touching state, so a network blip does not look like "everything left the set"
   and then fire every item on the next poll. `set -euo pipefail` and `curl --fail-with-body`.
4. Prefer `gh` for GitHub, `curl` + `jq` elsewhere. No other dependencies unless the user agrees.
5. Keep the action safe by default: least `allowedTools` that do the job, and
   prompts that say "do not push / post / transition" unless the user asked for that.

## When Redcar itself has to change

Most triggers fit the contract above. Some don't, for example one that needs a
new trigger mode (a webhook listener), a new field in `plugin.json`, a new
template variable, or a different way to start the session. Decide this in
step 1, before writing anything, and tell the user why the plugin alone can't do
it. Never work around the contract with hacks inside the plugin.

If Redcar has to change:

1. Make a local fork. If `~/Library/Application Support/Redcar/redcar-fork`
   doesn't exist, run `gh repo fork cap10morgan/redcar --clone=true --remote=true`
   into that folder (it sets `upstream` to cap10morgan/redcar). If it exists,
   `git fetch upstream` and branch from `upstream/main`.
2. On a new branch, make the smallest change that does the job. Follow the
   fork's `CLAUDE.md`: trigger-specific behavior stays in the plugin, and only
   generic capabilities go into Redcar. Run `swift build` and `swift test`, and
   add tests for new `RedcarCore` logic.
3. Build the plugin against the changed contract as usual, and update
   `docs/plugin-format.md` in the fork.
4. Tell the user how to run their fork (`swift run Redcar`, or
   `scripts/bundle.sh` for an app bundle). Redcar code changes need a relaunch;
   plugin changes still don't.
5. Separate what is generally reusable (a new trigger mode, a manifest field,
   a fix) from what only this trigger needs. If anything is reusable, offer to
   open an upstream pull request with just that part: commit it on its own
   branch, push to the fork, and run `gh pr create --repo cap10morgan/redcar`,
   explaining the use case. Ask before pushing, and show the PR link.

## Steps

1. Restate the trigger in two lines (what fires it, what the session then does),
   give its proposed name and category, and list the config it needs. Say
   whether Redcar itself needs to change (see above). Ask only about what you
   cannot reasonably guess.
2. Write the trigger into the drafts folder: `plugin.json`, `trigger.sh`
   (`chmod +x`), and `lib.sh` if used.
3. Test it before installing:
   - `jq -e . plugin.json` and `bash -n trigger.sh`.
   - Stub the external CLI on `PATH` to return fixture JSON and run the trigger
     three times with a temp `REDCAR_STATE_DIR`: first run prints nothing, an
     unchanged second run prints nothing, a run with one added item prints
     exactly that event. Also check that a failing stub exits non-zero.
   - If the user has credentials available, run it once for real with a temp
     state dir and show the stderr log.
4. Install: copy the draft folder to the installed plugins folder (if the id
   exists, confirm overwriting and bump `version`). Tell the user Redcar has
   picked it up and that they can fill in its settings under Triggers in the sidebar.
5. Offer to publish to the marketplace. Only if the user says yes:
   - The marketplace is a GitHub repo (default `cap10morgan/redcar-plugins`,
     or `$REDCAR_MARKETPLACE_REPO` if set) with plugins under `plugins/<id>/`.
   - Fork it with `gh repo fork --clone`, add the folder on a new branch, commit,
     push to the fork, and open a pull request with `gh pr create`. Show the PR link.
   - Never include secrets or the state folder.
