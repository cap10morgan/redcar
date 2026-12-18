# Redcar plugin format (v1)

A Redcar plugin watches for something (a Jira ticket moving, a review request, a red CI
run) and tells Redcar what to ask Claude Code to do about it.

A plugin is **a folder with a `plugin.json` and a script**. No compiling, no app restart.

```
~/Library/Application Support/Redcar/
  plugins/<plugin-id>/plugin.json   ← installed plugins; this folder is watched
  plugins/<plugin-id>/trigger.sh    ← anything executable
  config/<plugin-id>.json           ← settings the user typed (secrets go to the Keychain)
  state/<plugin-id>/                ← REDCAR_STATE_DIR, the plugin's own scratch space
  runs/<run-id>.jsonl               ← raw Claude Code transcripts
```

Only direct subfolders of `plugins/` are plugins. Folders starting with `.` are ignored.

Plugins that ship with the app (`Sources/Redcar/BundledPlugins`) are installed at launch and
updated when the app's copy changes, unless you edited the installed copy (a
`.redcar-bundled` checksum file tells the two apart). Copies installed before that file
existed are moved to `plugins/.backup/` before updating.

## Hot loading

Redcar watches `plugins/` (FSEvents, recursive). When any file in a plugin folder is
added, changed or removed, that plugin alone is stopped and reloaded; the others keep
running. Delete the folder and the plugin goes away. A broken `plugin.json` shows its
error in the Triggers screen instead of crashing anything.

## `plugin.json`

```json
{
  "schemaVersion": 1,
  "id": "github-review-requested",
  "name": "GitHub: review requested",
  "version": "0.1.0",
  "description": "Fires when someone asks you to review a pull request.",
  "author": "you",
  "icon": "eye",
  "category": "GitHub",
  "categoryIcon": "github.pdf",

  "login": { "command": ["./login.sh"], "check": ["./check-login.sh"] },

  "config": [
    { "key": "repo_path", "label": "Local checkout", "type": "path",   "required": true },
    { "key": "token",     "label": "GitHub token",   "type": "secret", "shared": true },
    { "key": "max_prs",   "label": "Max PRs",        "type": "number", "default": 10 },
    { "key": "drafts",    "label": "Include drafts", "type": "bool",   "default": false,
      "help": "Shown under the field." }
  ],

  "trigger": {
    "command": ["./trigger.sh"],
    "mode": "poll",
    "intervalSeconds": 120,
    "timeoutSeconds": 60,
    "fireOnFirstRun": false
  },

  "action": {
    "prompt": "Review {{event.url}} ({{event.data.repo}}#{{event.data.number}}). Leave your review as a draft.",
    "workingDirectory": "{{config.repo_path}}",
    "allowedTools": ["Read", "Grep", "Glob", "Bash(gh pr *)"],
    "permissionMode": "plan",
    "model": null,
    "appendSystemPrompt": null,
    "env": { "GH_CONFIG_DIR": "~/Library/Application Support/Redcar/accounts/github" },
    "autoRun": false
  }
}
```

| Field | Required | Meaning |
|---|---|---|
| `schemaVersion` | no (1) | Format version. Redcar refuses versions newer than it knows. |
| `id` | yes | Lowercase letters, digits, dashes. Should match the folder name. |
| `name` | yes | Shown in the app. |
| `version`, `description`, `author` | no | Shown in the app. |
| `icon` | no | An SF Symbol name, or an image file in the plugin folder (`icon.png`). |
| `category` | no | The tool the trigger mainly works with, e.g. `"Jira"` or `"GitHub"`. The Triggers screen groups by it (collapsed by default); missing means "Other". |
| `categoryIcon` | no | The tool's logo, an image file in the plugin folder (PDF or PNG work best; SVG works where macOS can read it). Shown beside the category name. Name a one-color logo `…Template.png` (e.g. `githubTemplate.png`) and it is tinted to suit light and dark mode, as with AppKit template images. |
| `config[]` | no | Settings the user fills in. See below. |
| `login` | no | One-button sign-in for the category's service. See below. |
| `trigger` | yes | How events are produced. See below. |
| `action` | yes | What Claude Code is asked to do. See below. |

### `config`

`type` is one of `string`, `secret`, `number`, `bool`, `path`.

- `secret` values live in the macOS Keychain (service `Redcar`, account `<plugin-id>.<key>`),
  never in `config/<id>.json`, and are **never** substituted into prompts.
- `path` values have `~` expanded.
- `bool` values are the strings `"true"` / `"false"`.
- A plugin with a `required` field that has no value doesn't start; the app shows "Needs settings".
- Keys are letters, digits and `_` (use `snake_case`).
- `"shared": true` makes a field belong to the plugin's **category** instead of the plugin:
  one GitHub token serves every GitHub trigger. Clicking any trigger opens a dialog with all
  its settings, shared or not; a shared value saved there applies to the whole category. Shared
  secrets are Keychain account `category.<Category>.<key>`.

### `login` (one-button sign-in)

```json
"login": { "command": ["./login.sh"], "check": ["./check-login.sh"], "logout": ["./logout.sh"] }
```

Signing in to a service should take as few steps as possible, ideally **no copy and paste**.
So rather than asking for a token in `config`, a plugin can declare a `login`. It belongs to
the category: the first plugin in the category that declares one is used. Each trigger's dialog
(click the trigger) then shows a **Log in** button, replaced by the account once signed in.

- Both commands run like a trigger (plugin folder, `REDCAR_CONFIG_*`, `REDCAR_STATE_DIR`),
  with stdin closed, so they must not prompt. Open the browser yourself (`open <url>`), and if
  the service shows a one-time code, put it on the clipboard (`pbcopy`).
- `command`: exit 0 once signed in (up to 5 minutes). Its output is shown live and
  prominently in the dialog, so print what the user needs to know there ("Your code is
  ABCD-1234 (already copied)"). Never open a Terminal window.
- Settings the login discovers (a site URL, an email) can be written as a JSON object of
  strings to the file named by `$REDCAR_LOGIN_CONFIG`. On exit 0 Redcar saves each value
  whose key a plugin in the category declares (shared keys once for the category, others
  per plugin) and the dialog shows them. Secret-typed and undeclared keys are ignored.
  `check` may write the same file when signed in; those values only fill settings that are
  still empty, so a sign-in made elsewhere (or before an app update) still shows up.
- `check`: exit 0 when signed in and print who as the first line ("Signed in as wes"); exit
  non-zero when not, with the reason as the first line. Optional, but without it Redcar can't
  show the status.
- `logout`: forget the sign-in (delete the token you stored) and exit 0. Optional; when
  present, the dialog shows **Log out** next to the account. Leave discovered settings alone
  so logging in again is quick. Redcar re-runs `check` afterwards, which stops the triggers.
- After a successful login the category's triggers restart.
- Prefer the vendor's own CLI web login (`gh auth login --web`, Atlassian's `acli`), which
  keeps credentials in that tool's store so the trigger just calls the CLI.

## Trigger protocol

The trigger is **any executable**: shell, Python, a compiled binary. Redcar runs it with:

- working directory = the plugin folder
- `command[0]` starting with `./` is resolved inside the plugin folder (it can't escape it);
  anything else (`python3`, `node`, `/bin/sh`) is looked up on the user's login-shell `PATH`,
  so Homebrew tools like `gh` and `jq` work even though the app was opened from Finder.
- environment:
  - `REDCAR_CONFIG_<KEY>` for each config value, key upper-cased (`base_url` → `REDCAR_CONFIG_BASE_URL`). Secrets included.
  - `REDCAR_STATE_DIR` — a writable folder that survives restarts and plugin updates. Keep cursors, ETags, "last seen" timestamps here.
  - `REDCAR_PLUGIN_ID`, `REDCAR_PLUGIN_DIR`, `REDCAR_TRIGGER_MODE`

It writes **one JSON event per line to stdout**:

```json
{"id": "pr-123-review-requested-2026-12-18T10:00:00Z", "title": "Review: Fix login bug (#123)", "url": "https://github.com/o/r/pull/123", "data": {"repo": "o/r", "number": 123}}
```

| Field | Required | Meaning |
|---|---|---|
| `id` | yes | Dedupe key. **Redcar fires each id once per plugin, ever** (last 5000 remembered). |
| `title` | yes | One line, shown in the Sessions screen. |
| `url` | no | "Open" link in the app; `{{event.url}}` in prompts. |
| `data` | no | Any JSON. Reach into it with `{{event.data.a.b}}` or `{{event.data.list.0}}`. |

Non-JSON stdout lines are logged and ignored. **stderr goes to the plugin's log** in the app,
so print diagnostics there.

### Modes

- **`poll`** (default): Redcar runs the command every `intervalSeconds` (min 15). It prints
  whatever currently matches and exits. Killed after `timeoutSeconds`. A non-zero exit is
  shown as an error and retried on the next interval.
- **`stream`**: Redcar starts the command once and keeps it running (for webhooks, long-poll,
  websockets). If it exits, Redcar restarts it with backoff (2s doubling to 5 min).

### Dedupe and "only new transitions"

Because Redcar remembers ids, a poll trigger can be stateless: print everything that
*currently* matches, and only new ids fire. Put the transition in the id when the same item
can match again later: `"JIRA-12:in-progress:<status-changed-at>"` fires again if the ticket
leaves "In Progress" and comes back; `"JIRA-12"` never does.

On a poll plugin's **first** successful run, every id is recorded as seen *without firing*,
so installing a plugin doesn't start a Claude run for every open PR. Set
`"fireOnFirstRun": true` to opt out. "Forget seen events" in the app resets this.

## Action

When an event fires, Redcar renders the prompt and runs, in `workingDirectory`:

```
claude -p "<prompt>" --output-format stream-json --verbose \
  [--allowedTools "<allowedTools joined with ,>"] [--permission-mode <permissionMode>] \
  [--model <model>] [--append-system-prompt <appendSystemPrompt>]
```

- `autoRun: false` (default): the event waits in **Sessions** until you click *Run Claude Code*.
  `autoRun: true`: it starts right away. At most 2 runs at once; the rest queue.
- Output streams into the Sessions screen (text, tool calls, results, cost). The raw stream is
  saved to `runs/<run-id>.jsonl`. *Copy resume command* gives `claude --resume <session>`
  to continue in a terminal.
- `env` adds environment variables to the Claude session, templated like `prompt` with a
  leading `~` expanded. Use it to point a CLI at the plugin's own login (`GH_CONFIG_DIR`).
- `claude` is found on the login-shell `PATH`, or set **Settings → Claude Code path**.
- Headless runs can't ask for permission, so anything not covered by `allowedTools` or
  `permissionMode` is denied (shown in the run). See the
  [headless docs](https://code.claude.com/docs/en/headless).

### Template variables

`{{event.id}}`, `{{event.title}}`, `{{event.url}}`, `{{event.data.<path>}}`,
`{{config.<key>}}` (not secrets), `{{plugin.id}}`, `{{plugin.name}}`, `{{plugin.version}}`,
`{{plugin.dir}}`. Unknown variables render as empty text. Objects and arrays render as JSON.

## Example

`Examples/plugins/hello-world` fires once a minute. Copy it into the plugins folder to try
the whole loop.
