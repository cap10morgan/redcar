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

Requirements: `bash`, `jq`, `curl`, and `gh` logged in (or a token in settings)
for the GitHub plugins. The GitHub issue trigger reads Projects, so its token
needs the `read:project` scope (`gh auth refresh -s read:project`). Jira uses an Atlassian API token with the enhanced JQL
search endpoint (`POST /rest/api/3/search/jql`).

Run the tests: `Tests/plugins/run.sh`. Redcar copies these folders into its plugins folder at launch if they are not installed yet (it never overwrites your edits).
