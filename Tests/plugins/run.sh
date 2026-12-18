#!/usr/bin/env bash
# Tests for the bundled trigger plugins. Stubs `gh` and `curl` on PATH so the
# triggers run against fixture JSON, then checks they fire only on transitions.
# Usage: Tests/plugins/run.sh   (needs bash, jq)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
plugins="$(cd "$here/../../Sources/Redcar/BundledPlugins" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
pass=0; fail=0

# Stubs print $STUB_DIR/response (and log args); exit $STUB_EXIT (default 0).
for cmd in gh curl security; do
  cat >"$work/bin/$cmd" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB_DIR/calls"
if [[ "$*" == "api user --jq .login" ]]; then echo wes; exit 0; fi
if [[ "$*" == find-generic-password* ]]; then echo ATATTtoken; exit "${SECURITY_EXIT:-0}"; fi
cat "$STUB_DIR/response"; exit "${STUB_EXIT:-0}"
STUB
  chmod +x "$work/bin/$cmd"
done
export PATH="$work/bin:$PATH" STUB_DIR="$work"

check() { # name expected actual
  if [[ "$2" == "$3" ]]; then pass=$((pass+1)); echo "ok   $1"
  else fail=$((fail+1)); echo "FAIL $1"; echo "  expected: $2"; echo "  actual:   $3"; fi
}
poll() { # plugin -> prints emitted event ids, one per line
  (cd "$plugins/$1" && ./trigger.sh 2>>"$work/stderr") | jq -r .id | sort | tr '\n' ' ' | sed 's/ $//'
}
reset() { rm -rf "$work/state"; export REDCAR_STATE_DIR="$work/state"; : >"$work/calls"; unset STUB_EXIT; }

pr() { jq -n --arg n "$1" '{html_url: "https://github.com/o/r/pull/\($n)", number: ($n|tonumber),
  title: "PR \($n)", repository_url: "https://api.github.com/repos/o/r", user: {login: "a"}, updated_at: "x"}'; }
prs() { local items=(); for n in "$@"; do items+=("$(pr "$n")"); done
  jq -s '{incomplete_results: false, items: .}' <<<"${items[*]:-}" >"$work/response"; }

echo "# github-review-requested"
reset
prs 1 2;   check "first poll emits nothing" "" "$(poll github-review-requested)"
prs 1 2;   check "unchanged set emits nothing" "" "$(poll github-review-requested)"
prs 1 2 3; check "new PR fires" "1" "$(poll github-review-requested | grep -c 'pull/3@' || true)"
prs 2 3;   check "PR leaving set emits nothing" "" "$(poll github-review-requested)"
prs 1 2 3; check "re-requested PR fires again" "1" "$(poll github-review-requested | grep -c 'pull/1@' || true)"
check "search uses review-requested:@me" "5" "$(grep -c ' review-requested:@me' "$work/calls")"
prs 1 2 3 4; export STUB_EXIT=1
out="$( (cd "$plugins/github-review-requested" && ./trigger.sh 2>/dev/null) || echo ERR)"
check "API failure exits non-zero" "ERR" "$out"
unset STUB_EXIT
check "API failure keeps old state so PR 4 still fires later" "1" "$(poll github-review-requested | grep -c 'pull/4@' || true)"
jq '.incomplete_results = true' "$work/response" >"$work/r2" && mv "$work/r2" "$work/response"
out="$( (cd "$plugins/github-review-requested" && ./trigger.sh 2>/dev/null) || echo ERR)"
check "incomplete search results are skipped" "ERR" "$out"
reset; export REDCAR_CONFIG_INCLUDE_TEAM_REQUESTS=false; prs 1; poll github-review-requested >/dev/null
check "team requests can be excluded" "1" "$(grep -c 'user-review-requested:@me' "$work/calls")"
unset REDCAR_CONFIG_INCLUDE_TEAM_REQUESTS

gi() { jq -n --arg n "$1" --arg st "${2:-In Progress}" --arg at "${3:-2026-01-01}" --arg proj "${4:-Board}" '{
  url: "https://github.com/o/r/issues/\($n)", number: ($n|tonumber), title: "Issue \($n)",
  repository: {nameWithOwner: "o/r"},
  projectItems: {nodes: [{project: {title: "Other"}, fieldValueByName: {name: "Todo", updatedAt: "x"}},
                         {project: {title: $proj}, fieldValueByName: {name: $st, updatedAt: $at}}]}}'; }
gis() { local items=(); for i in "$@"; do IFS=: read -r n st at proj <<<"$i"; items+=("$(gi "$n" "${st:-In Progress}" "${at:-2026-01-01}" "${proj:-Board}")"); done
  jq -s '{data: {search: {nodes: (. + [{}])}}}' <<<"${items[*]:-}" >"$work/response"; }

echo "# github-issue-in-progress"
reset
gis 1 2:Todo;   check "first poll emits nothing" "" "$(poll github-issue-in-progress)"
gis 1 2;        check "issue moved to In Progress fires" "https://github.com/o/r/issues/2@2026-01-01" "$(poll github-issue-in-progress)"
gis 1 2:Done;   check "issue leaving emits nothing" "" "$(poll github-issue-in-progress)"
gis 1 2:"In Progress":2026-02-01; check "moved back fires again" "https://github.com/o/r/issues/2@2026-02-01" "$(poll github-issue-in-progress)"
check "searches my open issues" "4" "$(grep -c 'assignee:@me' "$work/calls")"
reset; export REDCAR_CONFIG_PROJECT=Board
gis 1; poll github-issue-in-progress >/dev/null
gis 1 2:"In Progress":x:Elsewhere 3; check "project filter" "https://github.com/o/r/issues/3@2026-01-01" "$(poll github-issue-in-progress)"
unset REDCAR_CONFIG_PROJECT
echo '{"errors":[{"message":"INSUFFICIENT_SCOPES"}]}' >"$work/response"
out="$( (cd "$plugins/github-issue-in-progress" && ./trigger.sh 2>/dev/null) || echo ERR)"
check "GraphQL errors exit non-zero" "ERR" "$out"

issue() { jq -n --arg k "$1" --arg d "${2:-2026-01-01}" '{key: $k, fields: {summary: "S", status: {name: "In Progress"},
  issuetype: {name: "Task"}, priority: {name: "P2"}, project: {key: "P"}, statuscategorychangedate: $d}}'; }
issues() { local items=(); for i in "$@"; do items+=("$(issue ${i/:/ })"); done
  jq -s '{issues: ., isLast: true}' <<<"${items[*]:-}" >"$work/response"; }

echo "# jira-in-progress"
reset; export REDCAR_CONFIG_SITE="acme" REDCAR_CONFIG_EMAIL=e
issues P-1;      check "first poll emits nothing" "" "$(poll jira-in-progress)"
issues P-1 P-2;  check "newly in-progress issue fires" "jira:P-2@2026-01-01" "$(poll jira-in-progress)"
issues P-1;      check "issue leaving emits nothing" "" "$(poll jira-in-progress)"
issues P-1 P-2:2026-02-01; check "moved back to in progress fires again" "jira:P-2@2026-02-01" "$(poll jira-in-progress)"
check "uses enhanced JQL search on the site" "4" "$(grep -c 'https://acme.atlassian.net/rest/api/3/search/jql' "$work/calls")"
check "token comes from the Keychain" "1" "$(grep -c -- '-u e:ATATTtoken' <<<"$(grep search/jql "$work/calls" | head -1)")"
check "default JQL" "1" "$(grep search/jql "$work/calls" | head -1 | grep -c 'assignee = currentUser() AND status = \\"In Progress\\"')"
url="$(cd "$plugins/jira-in-progress" && issues P-1 P-3 && ./trigger.sh 2>/dev/null | jq -r .url)"
check "event url points at the issue" "https://acme.atlassian.net/browse/P-3" "$url"
export SECURITY_EXIT=1
out="$( (cd "$plugins/jira-in-progress" && ./trigger.sh 2>/dev/null) || echo ERR)"
check "not signed in exits non-zero" "ERR" "$out"
unset SECURITY_EXIT REDCAR_CONFIG_SITE REDCAR_CONFIG_EMAIL
out="$(HOME="$work/home" bash -c "cd '$plugins/jira-in-progress' && ./trigger.sh" 2>&1 || true)"
check "no saved account and no settings means not signed in" "1" "$(grep -c 'Not signed in to Jira' <<<"$out")"
mkdir -p "$work/home/Library/Application Support/Redcar/accounts"
echo '{"site":"https://saved.atlassian.net","email":"s@x"}' >"$work/home/Library/Application Support/Redcar/accounts/jira.json"
issues P-1; HOME="$work/home" bash -c "cd '$plugins/jira-in-progress' && ./trigger.sh" >/dev/null 2>&1 || true
check "uses the site and email saved by Log in" "1" "$(grep search/jql "$work/calls" | tail -1 | grep -c -- '-u s@x:ATATTtoken .*https://saved.atlassian.net/')"

echo "# shared lib"
check "lib.sh copies are identical" "1" "$(for f in "$plugins"/*/lib.sh; do cksum <"$f"; done | sort -u | wc -l | tr -d " ")"
for f in login.sh check-login.sh logout.sh; do
  check "GitHub $f copies are identical" "1" "$(for p in "$plugins"/github-*/; do cksum <"$p/$f"; done | sort -u | wc -l | tr -d " ")"
done
for f in "$plugins"/*/login.sh "$plugins"/*/check-login.sh "$plugins"/*/logout.sh; do
  check "$(basename "$(dirname "$f")")/$(basename "$f") is executable and parses" "ok" "$([[ -x "$f" ]] && bash -n "$f" && echo ok)"
done
for f in "$plugins"/*/plugin.json; do
  check "manifest $(basename "$(dirname "$f")") valid" "true" \
    "$(jq '(.id|type=="string") and (.name|type=="string") and (.category|type=="string") and (.login.command|type=="array")
      and (.trigger.command|type=="array") and (.action.prompt|type=="string")' "$f")"
done

echo; echo "$pass passed, $fail failed"
[[ $fail -eq 0 ]]
