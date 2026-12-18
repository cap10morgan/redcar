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
`login.sh`, with nothing to paste.
- GitHub: OAuth device flow. The code is copied for you and the GitHub page
  opens; click Authorize. Redcar keeps its own gh login
  (`~/Library/Application Support/Redcar/accounts/github`), separate from yours.
- Jira: Atlassian has no browser sign-in that a local app can use without a
  server-held secret, so Log in opens Atlassian's API token page and picks the
  token up from the clipboard when you click Copy. It is stored in the Keychain
  ("Redcar Jira") and the clipboard is cleared. Log in finds your Jira site
  and email by trying likely ones (git and GitHub emails, your email's domain,
  jira-cli config) against Jira; you only type them if none match.
Requirements: `bash`, `jq`, `curl` and `gh` (`brew install gh`).

Run the tests: `Tests/plugins/run.sh`. At launch Redcar installs these folders into its plugins folder and updates installed copies when they change here, but never a copy you edited.
