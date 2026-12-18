#!/usr/bin/env bash
# Redcar "Log out" for Jira: deletes the API token from the Keychain and the saved
# account. The site and email settings stay, so logging in again is quicker.
set -uo pipefail
source "$(dirname "$0")/account.sh"
emails=("${REDCAR_CONFIG_EMAIL:-}")
[[ -f "$JIRA_ACCOUNT_FILE" ]] && emails+=("$(jq -r '.email // empty' "$JIRA_ACCOUNT_FILE")")
for email in "${emails[@]}"; do
  [[ -n "$email" ]] && security delete-generic-password -s "Redcar Jira" -a "$email" >/dev/null 2>&1
done
rm -f "$JIRA_ACCOUNT_FILE"
exit 0
