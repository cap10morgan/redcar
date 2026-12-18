#!/usr/bin/env bash
# Redcar trigger: a Jira issue assigned to me moves to "In Progress".
# Runs a JQL search each poll and emits an event for each issue that newly
# matches: newly assigned to me while in progress, or newly moved to in progress.
#
# Config (env):
#   REDCAR_CONFIG_SITE    optional; overrides the site saved by Log in
#   REDCAR_CONFIG_EMAIL   optional; overrides the email saved by Log in
#   REDCAR_CONFIG_STATUS  status name, default "In Progress"
#   REDCAR_CONFIG_JQL     optional; overrides the whole query
source "$(dirname "$0")/lib.sh"

source "$(dirname "$0")/account.sh"
jira_account >&2 || exit 1
base="$JIRA_SITE"
state="$(redcar_state_dir)/in-progress.json"
status="${REDCAR_CONFIG_STATUS:-In Progress}"
jql="${REDCAR_CONFIG_JQL:-assignee = currentUser() AND status = \"${status//\"/\\\"}\" ORDER BY updated DESC}"

issues="[]"
next=""
for _ in $(seq 1 20); do   # at most 20 pages x 100 issues
  body="$(jq -cn --arg jql "$jql" --arg next "$next" '{
    jql: $jql, maxResults: 100,
    fields: ["summary", "status", "issuetype", "priority", "project", "statuscategorychangedate"]
  } + (if $next == "" then {} else {nextPageToken: $next} end)')"
  # Enhanced JQL search endpoint (the older /rest/api/3/search is deprecated).
  page="$(curl -sS --fail-with-body -u "$JIRA_EMAIL:$JIRA_TOKEN" \
    -H 'Accept: application/json' -H 'Content-Type: application/json' \
    -X POST "$base/rest/api/3/search/jql" --data "$body")"
  issues="$(jq -c --argjson acc "$issues" '$acc + .issues' <<<"$page")"
  next="$(jq -r '.nextPageToken // ""' <<<"$page")"
  [[ "$(jq -r '.isLast // true' <<<"$page")" == "true" || -z "$next" ]] && break
done

current="$(jq -c --arg base "$base" '[.[] | {
  key: .key,
  event: {
      # statuscategorychangedate changes each time the issue moves between
      # To Do / In Progress / Done, so moving back into progress fires again.
    id: "jira:\(.key)@\(.fields.statuscategorychangedate // "unknown")",
    title: "In progress: \(.key) \(.fields.summary)",
    url: "\($base)/browse/\(.key)",
    data: {key: .key, summary: .fields.summary, status: .fields.status.name,
           type: .fields.issuetype.name, priority: .fields.priority.name,
           project: .fields.project.key}
  }
}]' <<<"$issues")"

redcar_emit_new_transitions "$state" "$current"
