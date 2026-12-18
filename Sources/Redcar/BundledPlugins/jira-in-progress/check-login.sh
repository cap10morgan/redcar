#!/usr/bin/env bash
# Redcar login check for Jira: exit 0 and say who is signed in, or exit 1 with why not.
set -uo pipefail
source "$(dirname "$0")/account.sh"
jira_account || exit 1
me="$(curl -sS --fail -u "$JIRA_EMAIL:$JIRA_TOKEN" -H 'Accept: application/json' "$JIRA_SITE/rest/api/3/myself" 2>/dev/null)" || {
  echo "Jira rejected the saved token; log in again"; exit 1; }
echo "Signed in as $(jq -r .displayName <<<"$me") at ${JIRA_SITE#https://}"
