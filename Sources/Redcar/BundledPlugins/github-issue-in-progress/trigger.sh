#!/usr/bin/env bash
# Redcar trigger: a GitHub issue assigned to me moves to "In Progress".
# GitHub issues have no status of their own, so "In Progress" is the Status
# field of a GitHub Projects board the issue is on. Each poll finds my open
# issues whose Status matches and emits an event for each one that newly matches.
#
# Config (env):
#   REDCAR_CONFIG_STATUS       status name, default "In Progress"
#   REDCAR_CONFIG_PROJECT      optional; only this project (board title)
#   REDCAR_CONFIG_EXTRA_QUERY  optional extra search qualifiers, e.g. "org:acme"
#   REDCAR_CONFIG_TOKEN        optional; otherwise uses `gh auth` login.
#                              Needs the read:project scope: `gh auth refresh -s read:project`
source "$(dirname "$0")/lib.sh"

[[ -n "${REDCAR_CONFIG_TOKEN:-}" ]] && export GH_TOKEN="$REDCAR_CONFIG_TOKEN"
state="$(redcar_state_dir)/issue-in-progress.json"
status="${REDCAR_CONFIG_STATUS:-In Progress}"

query='query($q: String!) {
  search(query: $q, type: ISSUE, first: 100) {
    nodes {
      ... on Issue {
        url number title
        repository { nameWithOwner }
        projectItems(first: 20) {
          nodes {
            project { title }
            fieldValueByName(name: "Status") {
              ... on ProjectV2ItemFieldSingleSelectValue { name updatedAt }
            }
          }
        }
      }
    }
  }
}'
# Fails (non-zero) on any API error, so the saved state is left untouched.
results="$(gh api graphql -f query="$query" \
  -f q="is:issue is:open archived:false assignee:@me ${REDCAR_CONFIG_EXTRA_QUERY:-}")"
if [[ "$(jq '.errors // [] | length' <<<"$results")" != "0" ]]; then
  redcar_log "GitHub GraphQL errors: $(jq -c .errors <<<"$results")"
  exit 1
fi

current="$(jq -c --arg status "$status" --arg project "${REDCAR_CONFIG_PROJECT:-}" '
  [.data.search.nodes[] | select(.url != null) | . as $i |
   [.projectItems.nodes[] | select(.fieldValueByName.name == $status)
     | select($project == "" or .project.title == $project)] | first as $item |
   select($item != null) | {
    key: $i.url,
    event: {
      # The Status field updatedAt changes each time the card moves, so an issue
      # that moves back to In Progress fires again.
      id: "\($i.url)@\($item.fieldValueByName.updatedAt)",
      title: "In progress: \($i.repository.nameWithOwner)#\($i.number) \($i.title)",
      url: $i.url,
      data: {repo: $i.repository.nameWithOwner, number: $i.number, issueTitle: $i.title,
             project: $item.project.title, status: $item.fieldValueByName.name}
    }
  }]' <<<"$results")"

redcar_emit_new_transitions "$state" "$current"
