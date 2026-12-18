#!/usr/bin/env bash
# Redcar login check for Jira: exit 0 and say who is signed in, or exit 1 with why not.
set -uo pipefail
site="${REDCAR_CONFIG_SITE:-}"
site="${site%/}"; [[ -z "$site" || "$site" == https://* ]] || site="https://$site"
email="${REDCAR_CONFIG_EMAIL:-}"
[[ -n "$site" && -n "$email" ]] || { echo "Enter your Jira site and email"; exit 1; }
token="$(security find-generic-password -s "Redcar Jira" -a "$email" -w 2>/dev/null)" || { echo "Not signed in to Jira"; exit 1; }
me="$(curl -sS --fail -u "$email:$token" -H 'Accept: application/json' "$site/rest/api/3/myself" 2>/dev/null)" || {
  echo "Jira rejected the saved token; log in again"; exit 1; }
echo "Signed in as $(jq -r .displayName <<<"$me")"
