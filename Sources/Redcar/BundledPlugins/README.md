# Bundled trigger plugins

| Trigger | Category | Fires when | Session it starts |
|---|---|---|---|
| `jira-in-progress` | Jira | An issue assigned to you enters "In Progress" | Implements the ticket on a new branch and commits; no push |
| `github-issue-in-progress` | GitHub | An issue assigned to you has its GitHub Projects Status set to "In Progress" | Implements the issue on a new branch and commits; no push |
| `github-review-requested` | GitHub | A PR newly requests your review (you or your team) | Writes a review locally; posts nothing |

All three poll every 2 minutes and fire only on **transitions**: the first poll
records a baseline, so anything already in that state when the plugin starts
does not fire. Afterwards an item fires when it enters the watched set, and fires
again if it leaves and comes back (re-requested review, issue or ticket moved
back to In Progress). An API error exits non-zero without touching
saved state, so a network blip can't cause a burst of events.

The shared logic is in `lib.sh` (one identical copy per plugin, because each
plugin folder must be self-contained once installed). `Tests/plugins/run.sh` checks the
copies match.

Signing in: each category has a **Log in** button that runs the plugin's
`login.sh`. GitHub uses `gh auth login --web` (the one-time code goes on the
clipboard and the browser opens on the right page). Jira uses the Atlassian CLI's
browser sign-in, `acli jira auth login --web`. Nothing to create or paste.
Requirements: `bash`, `jq`, `gh` (`brew install gh`) and `acli`
(`brew tap atlassian/homebrew-acli && brew install acli`).

Run the tests: `Tests/plugins/run.sh`. At launch Redcar installs these folders into its plugins folder and updates installed copies when they change here, but never a copy you edited.
