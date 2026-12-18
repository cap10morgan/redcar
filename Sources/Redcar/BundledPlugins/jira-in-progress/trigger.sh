#!/usr/bin/env bash
# Redcar trigger: a Jira issue assigned to me moves to "In Progress".
# Runs a JQL search each poll with the Atlassian CLI (acli, signed in through
# the browser by login.sh) and emits an event for each issue that newly matches:
# newly assigned to me while in progress, or newly moved to in progress.
#
# Config (env):
#   REDCAR_CONFIG_STATUS  status name, default "In Progress"
#   REDCAR_CONFIG_JQL     optional; overrides the whole query
source "$(dirname "$0")/lib.sh"

state="$(redcar_state_dir)/in-progress.json"
status="${REDCAR_CONFIG_STATUS:-In Progress}"
jql="${REDCAR_CONFIG_JQL:-assignee = currentUser() AND status = \"${status//\"/\\\"}\" ORDER BY updated DESC}"

# Fails (non-zero) on any error, so the saved state is left untouched.
issues="$(acli jira workitem search --jql "$jql" --paginate --json \
  --fields "key,summary,status,issuetype,priority,project,statuscategorychangedate")"

# GUESS: acli's JSON is either a bare array of REST-style issues
# ({key, self, fields: {...}}) or {issues: [...]}; accept both.
current="$(jq -c '(if type == "array" then . else .issues end) | [.[] | . as $i |
  ($i.fields // $i) as $f |
  ($i.self // "" | capture("^(?<site>https://[^/]+)") .site // "") as $site |
  {
    key: $i.key,
    event: {
      # statuscategorychangedate changes each time the issue moves between
      # To Do / In Progress / Done, so moving back into progress fires again.
      id: "jira:\($i.key)@\($f.statuscategorychangedate // "unknown")",
      title: "In progress: \($i.key) \($f.summary)",
      url: (if $site == "" then null else "\($site)/browse/\($i.key)" end),
      data: {key: $i.key, summary: $f.summary, status: $f.status.name,
             type: $f.issuetype.name, priority: $f.priority.name,
             project: $f.project.key}
    }
  }]' <<<"$issues")"

redcar_emit_new_transitions "$state" "$current"
