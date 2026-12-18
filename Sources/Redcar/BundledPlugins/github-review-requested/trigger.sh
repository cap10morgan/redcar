#!/usr/bin/env bash
# Redcar trigger: a pull request newly requests my review.
# Polls GitHub search for open PRs awaiting my review and emits an event for
# each PR that was not awaiting my review on the previous poll.
#
# Config (env):
#   REDCAR_CONFIG_TOKEN                  optional; otherwise uses `gh auth` login
#   REDCAR_CONFIG_INCLUDE_TEAM_REQUESTS  "true" (default) also counts requests to my teams
#   REDCAR_CONFIG_EXTRA_QUERY            optional extra search qualifiers, e.g. "org:acme"
source "$(dirname "$0")/lib.sh"

[[ -n "${REDCAR_CONFIG_TOKEN:-}" ]] && export GH_TOKEN="$REDCAR_CONFIG_TOKEN"
state="$(redcar_state_dir)/review-requested.json"

qualifier="review-requested:@me"
[[ "${REDCAR_CONFIG_INCLUDE_TEAM_REQUESTS:-true}" == "false" ]] && qualifier="user-review-requested:@me"
query="is:pr is:open archived:false $qualifier ${REDCAR_CONFIG_EXTRA_QUERY:-}"

# Fails (non-zero) on any API error, so the saved state is left untouched.
results="$(gh api -X GET search/issues -f q="$query" -f per_page=100 -f sort=updated)"
if [[ "$(jq -r '.incomplete_results' <<<"$results")" == "true" ]]; then
  redcar_log "GitHub returned incomplete search results; skipping this poll"
  exit 1
fi

now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
current="$(jq -c --arg now "$now" '[.items[] |
  (.repository_url | sub("^.*/repos/"; "")) as $repo |
  {
    key: .html_url,
    event: {
      # A PR can leave and re-enter the set (review submitted, then re-requested),
      # so the dedupe id includes when we saw it enter.
      id: "\(.html_url)@\($now)",
      title: "Review requested: \($repo)#\(.number) \(.title)",
      url: .html_url,
      data: {repo: $repo, number: .number, prTitle: .title, author: .user.login,
             draft: (.draft // false), updatedAt: .updated_at}
    }
  }]' <<<"$results")"

redcar_emit_new_transitions "$state" "$current"
